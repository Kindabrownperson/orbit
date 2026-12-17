import SwiftUI
import Foundation

func validUSSymbol(_ symbol:String) -> Bool {
    (1...5).contains(symbol.utf8.count) && symbol.utf8.allSatisfy{(65...90).contains($0)}
}

func validHeader(_ token:String) -> Bool {
    !token.isEmpty && token.utf8.allSatisfy{(33...126).contains($0)}
}

enum Feed:String,CaseIterable {
    case fin = "Finnhub", twelve = "Twelve Data", alpaca = "Alpaca", massive = "Massive"
    var key:String {
        switch self {
        case .fin: return "FINNHUB_API_KEY"
        case .twelve: return "TWELVE_DATA_API_KEY"
        case .alpaca: return "APCA_API_KEY_ID"
        case .massive: return "MASSIVE_API_KEY"
        }
    }
    func request(_ s:String, _ keys:[String:String]) throws -> URLRequest {
        guard validUSSymbol(s) else {throw FeedError("Invalid ticker")}
        guard let token = keys[key], validHeader(token) else { throw FeedError("Missing credential") }
        let endpoint:String
        var headers = [String:String]()
        switch self {
        case .fin:
            endpoint = "https://finnhub.io/api/v1/quote?symbol=\(s)"
            headers["X-Finnhub-Token"] = token
        case .twelve:
            endpoint = "https://api.twelvedata.com/quote?symbol=\(s)&interval=1day&country=United%20States"
            headers["Authorization"] = "apikey \(token)"
        case .alpaca:
            endpoint = "https://data.alpaca.markets/v2/stocks/\(s)/snapshot?feed=sip"
            guard let secret = keys["APCA_API_SECRET_KEY"], validHeader(secret) else { throw FeedError("Missing secret") }
            headers["APCA-API-KEY-ID"] = token
            headers["APCA-API-SECRET-KEY"] = secret
        case .massive:
            endpoint = "https://api.massive.com/v2/snapshot/locale/us/markets/stocks/tickers/\(s)"
            headers["Authorization"] = "Bearer \(token)"
        }
        guard let url = URL(string:endpoint) else { throw FeedError("Bad symbol") }
        var req = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8)
        req.allHTTPHeaderFields = headers
        return req
    }
    func checkedBody(_ body:Data, _ response:URLResponse, for request:URLRequest) throws -> Data {
        guard let http=response as? HTTPURLResponse, http.url==request.url else {throw FeedError("Unexpected response")}
        guard http.statusCode==200 else {throw FeedError("HTTP \(http.statusCode)")}
        guard !(http.mimeType?.contains("html") ?? false) else {throw FeedError("Unexpected response format")}
        return body
    }
    func decode(_ data:Data, _ symbol:String) throws -> Tick {
        guard !data.isEmpty, data.count<=1_048_576 else {throw FeedError("Invalid response size")}
        typealias Object = [String:Any]
        guard let obj = try JSONSerialization.jsonObject(with:data) as? Object else {throw FeedError("No quote")}
        if let error=obj["error"], !(error is NSNull) {throw FeedError("Provider error")}
        if obj["success"] as? Bool == false {throw FeedError("Provider error")}
        for field in ["code","status","statusCode"] {
            if let value=obj[field], !(value is NSNull) {
                let code=String(describing:value).trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
                guard ["200","OK","SUCCESS"].contains(code) else {throw FeedError("Provider error")}
            }
        }
        if let supplied=obj["symbol"], supplied as? String != symbol {throw FeedError("Wrong symbol")}
        if let currency=obj["currency"], currency as? String != "USD" {throw FeedError("Wrong currency")}
        func num(_ o:Object?,_ key:String) throws -> Double {
            guard let value = o?[key], CFGetTypeID(value as CFTypeRef) != CFBooleanGetTypeID(), let n = Double(String(describing:value)), n.isFinite, n>0 else { throw FeedError("Missing or invalid "+key) }
            return n
        }
        switch self {
        case .fin: return try Tick(self,num(obj,"c"),num(obj,"pc"),num(obj,"t"))
        case .twelve:
            guard obj["symbol"] as? String == symbol, obj["currency"] as? String == "USD" else { throw FeedError("No matching USD quote") }
            return try Tick(self,num(obj,"close"),num(obj,"previous_close"),num(obj,"last_quote_at"))
        case .alpaca:
            let trade = obj["latestTrade"] as? Object
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            guard let ts = trade?["t"] as? String, let t = fmt.date(from:ts) ?? ISO8601DateFormatter().date(from:ts) else {throw FeedError("No trade timestamp")}
            if let s = obj["symbol"] as? String, s != symbol {throw FeedError("Wrong symbol")}
            return try Tick(self,num(trade,"p"),num(obj["prevDailyBar"] as? Object,"c"),t.timeIntervalSince1970)
        case .massive:
            guard let ticker = obj["ticker"] as? Object, ticker["ticker"] as? String == symbol else {throw FeedError("No matching quote")}
            let trade = ticker["lastTrade"] as? Object
            return try Tick(self,num(trade,"p"),num(ticker["prevDay"] as? Object,"c"),num(trade,"t")/1e9)
        }
    }
}
struct Tick {
    let source:Feed, price,prev,epoch:Double
    init(_ f:Feed,_ p:Double,_ c:Double,_ t:Double) {source=f; price=p; prev=c; epoch=t}
    var line:String { "\(source.rawValue)\t\(price)\t\(prev)\t\(epoch)\n" }
}
struct FeedError:Error {
    var message:String
    init(_ s:String) { message=s }
}
final class NoRedirect:NSObject,URLSessionTaskDelegate {
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void) {completionHandler(nil)}
}
func verifyTicks(_ ticks:[Tick],now:Double) throws -> [String] {
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/VerifyLive")
    p.standardInput=input; p.standardOutput=output; p.arguments=[String(now)]
    try p.run()
    input.fileHandleForWriting.write(Data(ticks.map(\.line).joined().utf8))
    input.fileHandleForWriting.closeFile()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let verdict = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:"\t")
    guard p.terminationStatus==0, verdict.count>=2 else { throw FeedError("Verifier failed") }
    return verdict
}
@MainActor final class LiveMonitor:ObservableObject {
    @Published var keys = ProcessInfo.processInfo.environment.filter { LiveMonitor.fields.contains($0.key) }
    static let fields = Feed.allCases.map(\.key)+["APCA_API_SECRET_KEY"]
    @Published var watch = UserDefaults.standard.string(forKey:"orbit.watch") ?? "MU, QCOM, INTC, TSLA, KLAC"
    @Published var status = "Ready for setup"
    @Published var log = [String]()
    @Published var running = false
    @Published var accepted = [String:(Quote,Double)]()
    // Read-only fallback for price reports that did not pass full verification.
    @Published private(set) var reports=[String:Quote]()
    @Published var interval = 60
    @Published private(set) var demo = false
    @Published private(set) var samples = [String:[Double]]()
    @Published private(set) var lastIssue = ""
    var watchedCount:Int {demo ? DemoFeed.symbols.count : symbols.count}
    var emptyReason:String {
        if !running {return missing ? "Add all four providers in Feeds, or try simulated prices." : "Start tracking in Feeds, or try simulated prices."}
        if !lastIssue.isEmpty {return "Waiting for fresh, matching quotes. See the verification log for details."}
        if !accepted.isEmpty {return "Quotes expired after 90 seconds. Waiting for fresh trades."}
        return "Waiting for all four prices to agree."
    }
    private var paused=[Feed:Int]()
    private var retryAfter=[Feed:Date]()
    private var worker:Task<Void,Never>?
    private let session = URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil)
    var missing:Bool { Self.fields.contains { keys[$0,default:""].isEmpty } }
    private var entries:[String] {
        var seen = Set<String>()
        return watch.uppercased().split { $0.isWhitespace || $0=="," }.map(String.init).filter {seen.insert($0).inserted}
    }
    var symbols:[String] { entries.filter { validUSSymbol($0) && !DemoFeed.symbols.contains($0) } }
    var skippedCount:Int { entries.count-symbols.count }
    var valid:Bool { (1...30).contains(symbols.count) }
    func record(_ line:String) {
        log.insert(Date().formatted(date:.omitted,time:.standard)+"  "+line,at:0)
        if log.count>300 { log.removeLast() }
    }
    func ranked(_ now:Double) -> [Quote] {
        guard running else {return []}
        var list = [Quote]()
        for (q,t) in accepted.values where now-t <= 90 && now >= t-5 {list.append(q)}
        return Self.rank(list)
    }
    func reported() -> [Quote] {
        guard running && !demo else {return []}
        return Self.rank(Array(reports.values))
    }
    private static func rank(_ quotes:[Quote]) -> [Quote] {
        var list=quotes
        list.sort { a,b in a.change == b.change ? a.id < b.id : a.change > b.change }
        var rank = 1
        return list.enumerated().map { i,q in
            if i>0 && q.change != list[i-1].change {rank=i+1}
            return Quote(date:q.date,id:q.id,company:q.company,close:q.close,change:q.change,rank:rank)
        }
    }
    func stop() {
        worker?.cancel(); worker=nil; running=false
        paused.removeAll(); retryAfter.removeAll()
        accepted.removeAll(); reports.removeAll(); samples.removeAll(); lastIssue=""
        if demo {log.removeAll()}
        demo=false; status="Stopped"
    }
    func startDemo() {
        guard !running else {return}
        log.removeAll()
        demo=true
        running=true
        worker=Task {
            var frame=0
            while !Task.isCancelled {
                let started=Date()
                await demoFrame(frame)
                if Task.isCancelled {return}
                frame+=1
                status="Simulated prices · Update "+String(frame)
                try? await Task.sleep(for:.seconds(max(0.1,3-Date().timeIntervalSince(started))))
            }
        }
    }
    func demoFrame(_ frame:Int) async {
        guard demo && running else {return}
        for (index,symbol) in DemoFeed.symbols.enumerated() {
            if Task.isCancelled {return}
            let epoch=Int(Date().timeIntervalSince1970)
            await refresh(symbol) { feed,_ in
                try DemoFeed.response(feed,index:index,frame:frame,epoch:epoch)
            }
        }
    }
    func start() {
        guard valid && !missing && !running else {return}
        log.removeAll()
        UserDefaults.standard.set(watch,forKey:"orbit.watch")
        running=true
        worker=Task {
            while !Task.isCancelled {
                let started=Date()
                for s in symbols {
                    if Task.isCancelled { return }
                    await refresh(s)
                }
                if Task.isCancelled { return }
                let wait = max(1, Double(interval)-Date().timeIntervalSince(started))
                status="Next sweep at "+Date().addingTimeInterval(wait).formatted(date:.omitted,time:.standard)
                try? await Task.sleep(for:.seconds(wait))
            }
        }
    }
    func refresh(_ symbol:String, fixture:((Feed,URLRequest) throws -> Data)?=nil) async {
        guard running, validUSSymbol(symbol), !demo || fixture != nil,
              fixture != nil || (!DemoFeed.symbols.contains(symbol) && symbols.contains(symbol)) else {return}
        let credentials = fixture == nil ? keys : DemoFeed.dummyKeys
        var failures = [String]()
        var ticks = [Tick]()
        for feed in Feed.allCases {
            if Task.isCancelled {return}
            if fixture == nil {
                if let code=paused[feed] {
                    failures.append(feed.rawValue+" HTTP "+String(code));continue
                }
                if let retry=retryAfter[feed],retry>Date() {
                    failures.append(feed.rawValue+" paused");continue
                }
            }
            status=symbol+"  /  "+feed.rawValue
            do {
                let req = try feed.request(symbol,credentials)
                let data:Data
                if let fixture {data = try fixture(feed,req)}
                else {
                    let (body,response) = try await session.data(for:req)
                    if let http=response as? HTTPURLResponse {
                        switch http.statusCode {
                        case 401,403: paused[feed]=http.statusCode
                        case 429,503:
                            let delay=Double(http.value(forHTTPHeaderField:"Retry-After") ?? "") ?? 60
                            retryAfter[feed]=Date().addingTimeInterval(max(60,min(3600,delay)))
                        default: break
                        }
                    }
                    data=try feed.checkedBody(body,response,for:req)
                }
                let tick = try feed.decode(data,symbol)
                if Task.isCancelled {return}
                guard tick.epoch.isFinite,tick.epoch>0,tick.epoch<=Date().timeIntervalSince1970+5,
                      ((tick.price-tick.prev)/tick.prev*100).isFinite else {throw FeedError("Invalid quote")}
                ticks.append(tick)
                if !demo {record(status+String(format:"  $%.2f  ",tick.price)+Date(timeIntervalSince1970:tick.epoch).formatted(date:.omitted,time:.standard))}
            } catch {
                if Task.isCancelled {return}
                let reason=(error as? FeedError)?.message ?? "Request failed"
                failures.append(feed.rawValue+" "+reason)
                // Suppress response bodies and individual transport errors in the graph.
            }
        }
        if Task.isCancelled {return}
        func reject(_ reason:String, partial:Bool=false) {
            // A bad sweep cannot erase the last good point or renew its expiry.
            if let old=accepted[symbol],Date().timeIntervalSince1970-old.1>90 {accepted[symbol]=nil}
            reports[symbol]=nil
            if partial, !demo, ticks.count>=2, let latest=ticks.max(by:{$0.epoch<$1.epoch}),
               latest.epoch<=Date().timeIntervalSince1970+5,
               ticks.allSatisfy({sessionDate($0.epoch)==sessionDate(latest.epoch) &&
                                 $0.price==latest.price && $0.prev==latest.prev}) {
                let delta=(latest.price-latest.prev)/latest.prev*100
                let stamp=Date(timeIntervalSince1970:latest.epoch).formatted(date:.abbreviated,time:.shortened)
                if delta.isFinite {
                    reports[symbol]=Quote(date:stamp,id:symbol,company:"\(ticks.count) feeds · "+stamp,
                                          close:latest.price,change:delta,rank:0)
                }
            }
            lastIssue=symbol+" · "+reason
            record(symbol+"  ·  Review  ·  "+reason)
        }
        do {
            guard ticks.count==Feed.allCases.count else {
                reject(failures.joined(separator:" · "),partial:true)
                return
            }
            let batch=ticks
            let result = try await Task.detached {
                try verifyTicks(batch,now:Date().timeIntervalSince1970)
            }.value
            guard !Task.isCancelled, running else {return}
            guard result[0]=="Pass", result.count==4, let p=Double(result[1]), let c=Double(result[2]),let spread=Double(result[3]),let t=ticks.map(\.epoch).min() else {
                reject(failures.isEmpty ? result[1] : failures.joined(separator:" · "));return
            }
            let time = Date(timeIntervalSince1970:t).formatted(date:.omitted,time:.standard)
            let change=((p-c)/c)*100
            guard p.isFinite, p>0, c.isFinite, c>0, change.isFinite, spread.isFinite else {
                reject("Invalid price or return");return
            }
            guard Date().timeIntervalSince1970-t<=90,
                  Set(ticks.map{sessionDate($0.epoch)}).count==1, (0...0.10).contains(spread) else {
                reject("Invalid quote time or spread");return
            }
            if let old=accepted[symbol],t<old.1 {return}
            lastIssue=""
            reports[symbol]=nil
            if accepted[symbol]?.1 != t || accepted[symbol]?.0.close != p {
                samples[symbol]=Array(((samples[symbol] ?? [])+[p]).suffix(20))
            }
            let label=demo ? "Simulated · " : "4 feeds · "
            accepted[symbol]=(Quote(date:time,id:symbol,company:label+time,close:p,change:change,rank:0),t)
            if fixture == nil, let q=accepted[symbol]?.0 {
                do {try saveObservation(q,epoch:t,previous:c,source:"Four verified feeds")}
                catch {record(symbol+" · Database write failed")}
            }
            record(symbol+String(format:"  ·  Verified  ·  spread %.3f%%",spread))
        } catch {if !Task.isCancelled {reject("Verifier unavailable")}}
    }
}

struct Setup:View {
    @ObservedObject var live:LiveMonitor
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {Text("Four-source tracking").font(.title2.bold());Spacer();Button("Done"){dismiss()} }
            Text("US stocks in USD · up to 30 symbols").foregroundStyle(dim)
            TextField("MU, QCOM, INTC",text:$live.watch).disabled(live.running)
            Picker("Sweep interval",selection:$live.interval) {
                ForEach([30,60,120,300],id:\.self) { Text("\($0)s") }
            }.pickerStyle(.segmented).disabled(live.running)
            if live.interval>90 {Text("Quotes expire before the next sweep. Choose 30s or 60s to avoid planned gaps.").font(.caption).foregroundStyle(.orange)}
            Divider()
            Text("Week · 1h and daily closes use Yahoo Finance without keys. The credentials below are for verified live quotes only.").foregroundStyle(ice).fixedSize(horizontal:false,vertical:true)
            Text("API credentials").font(.headline)
            Text("Kept in memory for this session. Use plans that include real-time US trades and Alpaca SIP. Each sweep requests one quote per provider per symbol.").foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
            ForEach(LiveMonitor.fields,id:\.self) { key in
                HStack {
                    Text(key).font(mono(11)).frame(width:185,alignment:.leading)
                    SecureField("Required",text:Binding(get:{live.keys[key] ?? ""},set:{ live.keys[key]=$0.trimmingCharacters(in:.whitespacesAndNewlines) })).disabled(live.running)
                }
            }
            Text("A quote expires after 90 seconds. All four times must be within 30 seconds. Price spread ≤ 0.10% and previous-close spread ≤ 0.01%.").font(.caption).foregroundStyle(dim).fixedSize(horizontal:false,vertical:true)
            if !live.valid { Text("Use 1–30 US tickers of 1–5 letters each.").foregroundStyle(coral) }
            else if live.skippedCount>0 {Text("Skipping \(live.skippedCount) invalid or simulated ticker(s).").foregroundStyle(.orange)}
            HStack {Spacer(); Button(live.running ? "Stop tracking" : "Start tracking") {
                if live.running {live.stop()} else {live.start()};dismiss()
            }.disabled(!live.running && (live.missing || !live.valid)).buttonStyle(.borderedProminent) }
        }.padding(26).frame(width:540).preferredColorScheme(.dark)
    }
}

// Offline contract checks. These synthetic observations never enter the dashboard.
@MainActor func testFeeds() async throws {
    let data = [
        #"{"c":101,"pc":100,"t":1700000000}"#,
        #"{"symbol":"MU","currency":"USD","close":"101.02","previous_close":"100","last_quote_at":1700000000}"#,
        #"{"latestTrade":{"p":101,"t":"2023-11-14T22:13:20.123456789Z"},"prevDailyBar":{"c":100}}"#,
        #"{"ticker":{"ticker":"MU","lastTrade":{"p":101,"t":1700000000000000000},"prevDay":{"c":100}}}"#
    ]
    let ticks = try zip(Feed.allCases,data).map {try $0.decode(Data($1.utf8),"MU")}
    let now=1700000002.0
    func check(_ xs:[Tick],_ expected:String,_ time:Double) throws {
        let result=try verifyTicks(xs,now:time)
        guard result.joined().contains(expected) else {throw FeedError(result.joined())}
        print(expected)
    }
    try check(ticks,"Pass",now)
    try check(ticks,"Stale",now+100)
    try check(Array(ticks.dropLast()),"Missing",now)
    try check(ticks.dropLast()+[ticks[0]],"duplicate",now)
    try check(ticks.dropLast()+[Tick(.massive,104,100,now)],"Prices differ",now)
    try check(ticks.dropLast()+[Tick(.massive,101,95,now)],"Previous closes",now)
    try check(ticks.dropLast()+[Tick(.massive,101,100,now-55)],"Mismatched",now)
    try check(ticks.dropLast()+[Tick(.massive,0,100,now)],"Invalid",now)
    try check(ticks,"Future",now-30)
    let monitor = LiveMonitor()
    monitor.keys = Dictionary(uniqueKeysWithValues:LiveMonitor.fields.map{($0,"test")})
    var sequence = [Feed]()
    let epoch = Int(Date().timeIntervalSince1970)
    let iso = ISO8601DateFormatter().string(from:Date())
    monitor.running=true
    await monitor.refresh("MU") { source,request in
        guard request.url?.scheme == "https", !request.url!.absoluteString.contains("test") else {throw FeedError("Request structure")}
        sequence.append(source)
        let body=data[sequence.count-1].replacingOccurrences(of:"1700000000",with:String(epoch))
          .replacingOccurrences(of:"2023-11-14T22:13:20.123456789Z",with:iso)
        return Data(body.utf8)
    }
    guard sequence == Feed.allCases, monitor.ranked(Double(epoch)).first?.close==101, monitor.ranked(Double(epoch+91)).isEmpty else {throw FeedError("Sequential check failed")}
    await monitor.refresh("MU") { _,_ in throw FeedError("Simulated outage") }
    guard monitor.ranked(Double(epoch)).first?.close==101,
          monitor.ranked(Double(epoch+91)).isEmpty,monitor.samples["MU"]?.count==1,
          monitor.log.first?.contains("Review")==true else {throw FeedError("Outage changed a verified point")}
    print("Sequential sweep, verification, expiry and outage passed")
}
