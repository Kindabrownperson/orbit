import Foundation

// Local fixtures exercise each production decoder and the bundled Haskell verifier.
// No network requests, user tokens or quote persistence are involved.
enum DemoFeed {
    static let symbols = (0..<30).map { i in
        "SIM"+String(UnicodeScalar(65+i/26)!)+String(UnicodeScalar(65+i%26)!)
    }
    static let dummyKeys=Dictionary(uniqueKeysWithValues:(Feed.allCases.map(\.key)+["APCA_API_SECRET_KEY"]).map{($0,"fixture")})
    static func response(_ feed:Feed,index:Int,frame:Int,epoch:Int) throws -> Data {
        let symbol=symbols[index]
        let previous=Double(40+index*7)
        let move=sin(Double(index)*1.81+Double(frame)*0.52)*4.3+cos(Double(frame+index)*0.49)*1.2
        let price=(previous*(1+move/100)*100).rounded()/100
        let obj:[String:Any]
        switch feed {
        case .fin: obj=["c":price,"pc":previous,"t":epoch]
        case .twelve: obj=["symbol":symbol,"currency":"USD","close":String(price),"previous_close":String(previous),"last_quote_at":epoch]
        case .alpaca:
            let stamp=ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(epoch)))
            obj=["symbol":symbol,"latestTrade":["p":price,"t":stamp] as [String:Any],"prevDailyBar":["c":previous]]
        case .massive:
            obj=["ticker":["ticker":symbol,"lastTrade":["p":price,"t":epoch*1_000_000_000] as [String:Any],"prevDay":["c":previous]] as [String:Any]]
        }
        return try JSONSerialization.data(withJSONObject:obj)
    }
}

@MainActor func testMoverPlot() async throws {
    let m=LiveMonitor()
    m.keys=[:]
    guard m.missing else {throw FeedError("Invalid setup")}
    m.watch="mu, MU INTC"
    guard m.symbols==["MU","INTC"] else {throw FeedError("Symbol normalisation")}
    m.watch=DemoFeed.symbols.joined(separator:",")
    guard !m.valid, m.symbols.isEmpty else {throw FeedError("Demo symbols eligible for network requests")}
    m.watch=DemoFeed.symbols.map {String($0.suffix(2))}.joined(separator:",")
    guard m.valid else {throw FeedError("30 symbols rejected")}
    m.watch+=",EXTRA"
    guard !m.valid else {throw FeedError("31 symbols accepted")}
    m.running=true
    var first=[Quote]()
    for frame in 0..<2 {
        let epoch=Int(Date().timeIntervalSince1970)
        for (i,symbol) in DemoFeed.symbols.enumerated() {
            await m.refresh(symbol) { source,request in
                try DemoFeed.response(source,index:i,frame:frame,epoch:epoch)
            }
        }
        let rows=m.ranked(Double(epoch))
        guard rows.count==30,rows.first!.change>0,rows.last!.change<0,
              zip(rows,rows.dropFirst()).allSatisfy({$0.change >= $1.change}),
              m.ranked(Double(epoch+90)).count==30,m.ranked(Double(epoch+91)).isEmpty
        else {throw FeedError("Fixture ranking or expiry failed")}
        if frame==0 {first=rows} else {
            guard first.map(\.id) != rows.map(\.id),m.samples.count==30,
                  m.samples.values.allSatisfy({$0.count==2}) else {throw FeedError("Prices did not update")}
        }
        print("Simulated sweep",frame+1,"leader",rows[0].id,rows[0].percent,"nodes",rows.count)
    }
    // Check that the unsized graph never tries to draw an invalid direction,
    // and each node fits inside the plot at the default zoom.
    for width in [690.0,916,1440] {
        for n in 1...30 {
            let size=CGSize(width:width,height:width*0.72)
            for rotation in [0.0,0.25,1.5,3.14] {
                let layout=OrbitLayout(size:size,count:n,zoom:1,rotation:rotation)
                for i in 0..<n {
                    let p=layout.position(i),r=layout.radius(i,i%2==0 ? -99:1000)
                    guard p.x>=r,p.y>=r,p.x+r<=size.width,p.y+r<=size.height else {throw FeedError("Clipped node")}
                    for j in 0..<i {
                        let q=layout.position(j)
                        guard hypot(p.x-q.x,p.y-q.y) >= r+layout.radius(j,1000) else {throw FeedError("Overlap at count "+String(n))}
                    }
                }
            }
        }
    }
    m.accepted.removeAll()
    for (i,name) in ["BBB","AAA","CCC"].enumerated() {
        m.accepted[name]=(Quote(date:"test",id:name,company:"Test",close:100,change:i==2 ? -1:0,rank:0),1000)
    }
    let tied=m.ranked(1000)
    guard tied.map(\.id)==["AAA","BBB","CCC"],tied.map(\.rank)==[1,1,3] else {throw FeedError("Tie order")}
    m.stop()
    guard m.ranked(1000).isEmpty,m.samples.isEmpty else {throw FeedError("Stop left stale chart")}
    print("Live plot checks passed · 360 layout cases, ties, redraw inputs, expiry and stop")
}

// Replay a two-source response and keep it outside verified results, even when
// the two prices match. The other two providers returned HTTP errors.
@MainActor func testPartialReports() async throws {
    let monitor=LiveMonitor()
    monitor.running=true
    for (name,price,prior) in [("DELL",300.80,329.99),("GOOGL",268.85,271.98)] {
        await monitor.refresh(name) { feed,_ in
            switch feed {
            case .fin: return try JSONSerialization.data(withJSONObject:["c":price,"pc":prior,"t":1797022800.0])
            case .twelve: return try JSONSerialization.data(withJSONObject:["symbol":name,"currency":"USD","close":price,"previous_close":prior,"last_quote_at":1797022740] as [String:Any])
            case .alpaca: throw FeedError("HTTP 401")
            case .massive: throw FeedError("HTTP 403")
            }
        }
    }
    let rows=monitor.reported()
    guard monitor.accepted.isEmpty,rows.map(\.id)==["GOOGL","DELL"],
          rows.map(\.percent)==["-1.15%","-8.85%"],
          monitor.lastIssue.contains("401"),monitor.lastIssue.contains("403")
    else {throw FeedError("Partial quote separation failed")}
    print("Two-feed replay",rows.map{$0.id+" "+$0.percent},"· 0 verified")
    await monitor.refresh("DELL") {feed,_ in
        switch feed {
        case .fin: return Data(#"{"c":300.8,"pc":329.99,"t":1797022800}"#.utf8)
        case .twelve: return Data(#"{"symbol":"DELL","currency":"USD","close":302,"previous_close":329.99,"last_quote_at":1797022740}"#.utf8)
        default: throw FeedError("Unavailable")
        }
    }
    guard monitor.reports["DELL"]==nil else {throw FeedError("Conflicting prices shown")}
    monitor.stop()
    guard monitor.reports.isEmpty else {throw FeedError("Stop left reported prices")}
}

@MainActor func testRejectedResponses() async throws {
    let mixed=LiveMonitor()
    mixed.watch="MU, ../, SIMAA, TSLA, MU"
    guard mixed.valid, mixed.symbols==["MU","TSLA"],mixed.skippedCount==2 else {throw FeedError("Invalid symbols disrupted sweep")}
    let feed=Feed.fin
    let keys=DemoFeed.dummyKeys
    for bad in ["","MU/","MU?extra=1","MU\n","TOOLONG"] {
        guard (try? feed.request(bad,keys))==nil else {throw FeedError("Invalid HTTP request sent")}
    }
    let req=try feed.request("MU",keys)
    for code in [301,400,401,403,404,429,500,503] {
        let response=HTTPURLResponse(url:req.url!,statusCode:code,httpVersion:nil,headerFields:nil)!
        guard (try? feed.checkedBody(Data(),response,for:req))==nil else {throw FeedError("HTTP error accepted")}
    }
    for body in ["", "{}", "not JSON", "<html>Error</html>",
                 #"{"error":"bad","c":1,"pc":1,"t":1}"#,
                 #"{"symbol":"DELL","c":1,"pc":1,"t":1}"#,
                 #"{"code":401,"c":1,"pc":1,"t":1}"#,
                 #"{"status":"error","c":1,"pc":1,"t":1}"#,
                 #"{"success":false,"c":1,"pc":1,"t":1}"#,
                 #"{"c":true,"pc":1,"t":1}"#] {
        guard (try? feed.decode(Data(body.utf8),"MU"))==nil else {throw FeedError("Error body accepted")}
    }
    let monitor=LiveMonitor()
    monitor.running=true
    let epoch=Int(Date().timeIntervalSince1970)
    for index in [0,1] {
        let s=DemoFeed.symbols[index]
        await monitor.refresh(s) { provider,_ in
            if index==0 {return Data("bad response".utf8)}
            return try DemoFeed.response(provider,index:index,frame:1,epoch:epoch)
        }
    }
    guard monitor.ranked(Double(epoch)).map(\.id)==[DemoFeed.symbols[1]],
          monitor.samples[DemoFeed.symbols[0]]==nil else {throw FeedError("One bad ticker broke the graph")}
    print("Blocked invalid requests, HTTP errors and malformed responses · other tickers still update")
}

func testGraphInput() throws {
    let good="2026-12-11\tMU\tMicron\t101\t1\t1\n"
    let prior=try Tape(rankData:Data(good.utf8))
    for invalid in ["", "HTTP 500", "<html>Error</html>", "{\"error\":true}", good+good,
                    good.replacingOccurrences(of:"101",with:"nan"),
                    good.replacingOccurrences(of:"MU",with:"SIMAA"),
                    good+"2026-12-11\tTSLA\tTesla\t200\t0\t4\n",
                    good+"2026-12-12\tTSLA\tTesla\t200\t0\t1\n"] {
        let refresh=try? Tape(rankData:Data(invalid.utf8))
        guard refresh==nil, (refresh ?? prior).days.first?.first?.close==101
            else {throw FeedError("Bad graph input replaced the prior series")}
    }
    print("Invalid or incomplete graph data skipped · previous prices retained")
}
