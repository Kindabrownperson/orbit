import SwiftUI
import AppKit

// Explicit property wrapper for command-line toolchains without SwiftUIMacros.
typealias OrbitState<Value> = SwiftUI.State<Value>

struct Quote: Identifiable {
    let date, id, company: String
    let close, change: Double
    let rank: Int
    var percent: String { String(format: "%+.2f%%", change) }
    var color: Color { change < 0 ? coral : (change == 0 ? dim : mint) }
}
struct Tape {
    var days: [[Quote]]
    var byDay: [[String:Quote]]
    init(empty:Void) {days=[];byDay=[]}
    init(hourly:Bool = false) throws {
        let bundle = Bundle.main.bundleURL
        let root = bundle.deletingLastPathComponent()
        let process = Process(), pipe = Pipe()
        process.executableURL = bundle.appendingPathComponent("Contents/MacOS/Orbit")
        process.arguments = [root.appendingPathComponent("futures.sqlite3").path]
        if hourly {process.arguments?.append("--hourly")}
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        try self.init(rankData:data)
    }
    init(rankData:Data) throws {
        guard let output=String(data:rankData,encoding:.utf8) else {throw CocoaError(.fileReadCorruptFile)}
        var result = [[Quote]]()
        for row in output.split(separator:"\n") {
            let t = row.split(separator:"\t",omittingEmptySubsequences:false).map(String.init)
            guard t.count == 6, !t[0].isEmpty, !t[2].isEmpty,
                  validUSSymbol(t[1]), !DemoFeed.symbols.contains(t[1]),
                  let p=Double(t[3]), p.isFinite, p>0,
                  let r=Double(t[4]), r.isFinite, let k=Int(t[5]) else {throw CocoaError(.fileReadCorruptFile)}
            if result.last?.first?.date != t[0] {
                guard (result.last?.first?.date ?? "") < t[0] else {throw CocoaError(.fileReadCorruptFile)}
                result.append([])
            }
            let index=result.count-1
            if let prev=result[index].last {
                guard prev.change>=r, k == (prev.change==r ? prev.rank : result[index].count+1)
                    else {throw CocoaError(.fileReadCorruptFile)}
            } else if k != 1 {throw CocoaError(.fileReadCorruptFile)}
            result[index].append(Quote(date:t[0],id:t[1],company:t[2],close:p,change:r,rank:k))
        }
        guard let first=result.first else {throw CocoaError(.fileReadCorruptFile)}
        let universe=Set(first.map(\.id))
        guard result.allSatisfy({$0.count==universe.count && Set($0.map(\.id))==universe})
            else {throw CocoaError(.fileReadCorruptFile)}
        days = result
        byDay = result.map { Dictionary($0.map { ($0.id,$0) },uniquingKeysWith:{ a,_ in a }) }
    }
    func history(_ symbol:String,_ day:Int) -> [Quote] {
        byDay[max(day-19,0)...day].compactMap { $0[symbol] }
    }
    func correlation(_ a:String,_ b:String,_ day:Int) -> Double? {
        let xy: [(Double,Double)] = byDay[max(0,day-19)...day].compactMap { book in
            guard let x = book[a], let y = book[b] else { return nil }
            return (x.change,y.change)
        }
        guard xy.count == 20 else { return nil }
        let x = xy.reduce(0) { $0+$1.0 }/20, y = xy.reduce(0) { $0+$1.1 }/20
        var xx = 0.0, yy = 0.0, c = 0.0
        for (u,v) in xy { xx += (u-x)*(u-x); yy += (v-y)*(v-y); c += (u-x)*(v-y) }
        return xx*yy > 0 ? c/sqrt(xx*yy) : nil
    }
}

let night = Color(red:0.031,green:0.05,blue:0.081)
let panel = Color(red:0.053,green:0.079,blue:0.117)
let dim = Color(red:0.58,green:0.66,blue:0.74)
let mint = Color(red:0.31,green:0.97,blue:0.76)
let ice = Color(red:0.42,green:0.78,blue:1)
let coral = Color(red:1,green:0.43,blue:0.48)
let hair = Color.white.opacity(0.105)
func mono(_ size:Double,_ weight:Font.Weight = .medium) -> Font {
    .system(size:size,weight:weight,design:.monospaced)
}
func dayLabel(_ s:String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier:"en_GB")
    f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from:s) else { return s }
    f.dateFormat = "d MMM yyyy"
    return f.string(from:d)
}
struct Spark: View {
    var prices:[Double]
    var color:Color
    var body:some View {
        Canvas { c,s in
            guard prices.count>1, prices.allSatisfy({$0.isFinite && $0>0}), let lo = prices.min(), let hi = prices.max() else { return }
            var p = Path()
            for (i,v) in prices.enumerated() {
                let x = Double(i)*s.width/Double(prices.count-1)
                let y = 3+(s.height-6)*((hi-v)/max(hi-lo,0.00001))
                if i==0 {p.move(to:CGPoint(x:x,y:y))} else {p.addLine(to:CGPoint(x:x,y:y))}
            }
            c.stroke(p,with:.color(color),lineWidth:1.65)
            p.addLine(to:CGPoint(x:s.width,y:s.height))
            p.addLine(to:CGPoint(x:0,y:s.height))
            c.fill(p,with:.linearGradient(Gradient(colors:[color.opacity(0.28),color.opacity(0)]),startPoint:.zero,endPoint:CGPoint(x:0,y:s.height)))
        }
    }
}

struct OrbitLayout {
    let size:CGSize
    let count:Int
    let zoom,rotation:Double
    var mid:CGPoint { CGPoint(x:size.width/2,y:size.height/2) }
    var scale:Double { min(size.width/800,size.height/660)*zoom }
    var rings:[Double] { count>10 ? [112,201,285] : [154,267] }
    func point(_ radius:Double,_ degrees:Double) -> CGPoint {
        let theta = degrees * .pi/180 + rotation
        return CGPoint(x:mid.x+cos(theta)*radius*scale*1.23,y:mid.y+sin(theta)*radius*scale)
    }
    func position(_ i:Int) -> CGPoint {
        if i==0 {return mid}
        if count<=5 {return point(205,45+Double(i)*90)}
        if count<=10 {
            if i<=3 {return point(154,-90+Double(i-1)*120)}
            return point(267,160+Double(i-4)*60)
        }
        if i<=5 {return point(112,-90+Double(i-1)*72)}
        if i<=15 {return point(201,-140+Double(i-6)*36)}
        return point(285,-174+Double(i-16)*360/Double(max(14,count-16)))
    }
    func radius(_ i:Int,_ change:Double) -> Double {
        let base:Double = count>10 ? (i==0 ? 42 : 28) : (i==0 ? 58 : 36)
        return (base+min(abs(change),10)*(count>10 ? 0.26 : 1.25))*scale
    }
    func oval(_ r:Double) -> Path {
        let a = r*scale
        return Path(ellipseIn:CGRect(x:mid.x-a*1.23,y:mid.y-a,width:a*2.46,height:a*2))
    }
}

struct Sky:View {
    let tape:Tape
    let day:Int
    let quotes:[Quote]
    let focus:String
    let links:Bool
    let pick:(String)->Void
    @OrbitState private var zoom = 1.0
    @OrbitState private var angle = 0.0
    @GestureState private var drag = 0.0
    @GestureState private var pinch = 1.0
    var body:some View {
        GeometryReader { proxy in
            let layout = OrbitLayout(size:proxy.size,count:quotes.count,zoom:max(0.65,min(zoom*pinch,1.7)),rotation:angle+drag)
            ZStack {
                RadialGradient(colors:[ice.opacity(0.09),night],center:.center,startRadius:0,endRadius:proxy.size.width*0.58)
                Canvas { ctx,size in
                    for i in 0..<420 {
                        let x = (sin(Double(i)*38.79)+1)*size.width/2
                        let y = (sin(Double(i)*11.37)+1)*size.height/2
                        let w:Double = i%11==0 ? 1.8 : 1
                        ctx.fill(Path(ellipseIn:CGRect(x:x,y:y,width:w,height:w)),with:.color(ice.opacity(i%4==0 ? 0.38:0.16)))
                    }
                    for r in (quotes.count<=5 ? [110,205,267] : layout.rings) {
                        ctx.stroke(layout.oval(r),with:.color(ice.opacity(0.20)),lineWidth:0.8)
                        ctx.stroke(layout.oval(r+6),with:.color(ice.opacity(0.12)),style:StrokeStyle(lineWidth:0.8,dash:[2,6]))
                    }
                    for i in 0..<120 {
                        var tick = Path()
                        tick.move(to:layout.point(301,Double(i)*3))
                        tick.addLine(to:layout.point(i%5==0 ? 308:303,Double(i)*3))
                        ctx.stroke(tick,with:.color(ice.opacity(i%5==0 ? 0.45:0.2)),lineWidth:1)
                    }
                    drawLinks(&ctx,layout)
                }
                ForEach(Array(quotes.enumerated()),id:\.element.id) { i,q in
                    node(i,q,layout)
                        .position(layout.position(i))
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance:6).updating($drag) { v,s,_ in s = v.translation.width/170 }.onEnded { angle += $0.translation.width/170 })
            .simultaneousGesture(MagnificationGesture().updating($pinch) { v,s,_ in s = v }.onEnded { zoom = max(0.65,min(zoom * $0,1.7)) })
            .clipped()
            .overlay(alignment:.bottomLeading) {
                HStack(spacing:15) {
                    Button { zoom = max(0.65,zoom-0.1) } label:{Image(systemName:"minus")}
                    Button { zoom = 1; angle = 0 } label:{Image(systemName:"scope")}.help("Reset view")
                    Button { zoom = min(1.7,zoom+0.1) } label:{Image(systemName:"plus")}
                }.font(.system(size:13)).buttonStyle(.plain).foregroundStyle(dim).padding(11).background(panel,in:Capsule()).padding(12)
            }
        }
    }
    func drawLinks(_ ctx:inout GraphicsContext,_ layout:OrbitLayout) {
        let from = quotes.firstIndex { $0.id == focus } ?? 0
        for (i,q) in quotes.enumerated() {
            let j = links ? from : i-1
            guard j>=0 && j != i else { continue }
            let a = layout.position(j), b = layout.position(i)
            let x = b.x-a.x, y = b.y-a.y, d = hypot(x,y)
            guard d>0 && d.isFinite else {continue}
            let dx = x/d, dy = y/d
            var color = ice.opacity(0.62), width = 1.2
            if links {
                guard let r = tape.correlation(focus,q.id,day) else { continue }
                color = (r>=0 ? ice : coral).opacity(0.35+abs(r)*0.6)
                width = 0.65+3.5*abs(r)
            }
            let start = layout.radius(j,quotes[j].change)+3, end = layout.radius(i,q.change)+5
            let p = CGPoint(x:b.x-dx*end,y:b.y-dy*end)
            var line = Path()
            line.move(to:CGPoint(x:a.x+dx*start,y:a.y+dy*start))
            line.addLine(to:p)
            ctx.stroke(line,with:.color(color),lineWidth:width)
            if !links && q.rank != quotes[j].rank {
                var arrow = Path()
                arrow.move(to:CGPoint(x:p.x-8*dx+4*dy,y:p.y-8*dy-4*dx))
                arrow.addLine(to:p)
                arrow.addLine(to:CGPoint(x:p.x-8*dx-4*dy,y:p.y-8*dy+4*dx))
                ctx.stroke(arrow,with:.color(ice),lineWidth:1.4)
            }
        }
    }
    func node(_ i:Int,_ q:Quote,_ l:OrbitLayout) -> some View {
        let r = l.radius(i,q.change)
        let selected = focus==q.id
        let tint = q.change<0 ? coral : (i==0 ? mint : ice)
        let rho = links && !selected ? tape.correlation(focus,q.id,day) : nil
        return Button { pick(q.id) } label: {
            ZStack {
                Circle().fill(night)
                Circle().fill(LinearGradient(colors:[tint.opacity(selected ? 0.34 : 0.20),tint.opacity(0.045)],startPoint:.topLeading,endPoint:.bottomTrailing))
                    .overlay(Circle().stroke(tint.opacity(selected ? 1:0.7),lineWidth:selected ? 2:1))
                    .shadow(color:tint.opacity(selected ? 0.55:0.17),radius:selected ? 18:7)
                if selected { Circle().stroke(tint.opacity(0.5),lineWidth:1).padding(-5) }
                VStack(spacing:r*0.05) {
                    if r>36 { Text("#\(q.rank)").font(mono(r*0.20)).foregroundStyle(tint) }
                    Text(q.id).font(.system(size:r*0.36,weight:.bold,design:.rounded))
                    Text(rho.map {String(format:"%+.2f",$0)} ?? q.percent).font(mono(r*0.28,.semibold)).foregroundStyle(rho == nil ? q.color : (rho! < 0 ? coral:ice))
                }.minimumScaleFactor(0.6).lineLimit(1)
            }.frame(width:r*2,height:r*2).contentShape(Circle())
        }.buttonStyle(.plain).help("\(q.company) · \(q.percent) · #\(q.rank)")
    }
}

struct Dashboard: View {
    enum Mode {case daily, week, world, live}
    @StateObject private var world = WorldMonitor()
    @OrbitState private var mode = Mode.daily
    var tracking:Bool {mode == .live}
    var hourly:Bool {mode == .week}
    @OrbitState private var dailyTape:Tape
    @OrbitState private var weekTape:Tape?
    var tape:Tape {hourly ? (weekTape ?? dailyTape) : dailyTape}
    @OrbitState private var weekIndex = 0
    @OrbitState private var dailyIndex:Int
    var day:Int {
        get {hourly ? weekIndex : dailyIndex}
        nonmutating set {if hourly {weekIndex=newValue} else {dailyIndex=newValue}}
    }
    @OrbitState private var weekMessage = "Yahoo Finance · 5 trading days"
    @OrbitState private var weekUpdating = false
    @OrbitState private var nextWeekCheck = Date.distantPast
    func syncWeek() {
        guard !weekUpdating else {return}
        weekUpdating=true
        Task {
            let (message,refreshed)=await updateHistory(hourly:true)
            if let refreshed {
                let follow = weekTape == nil || weekIndex == (weekTape?.days.count ?? 0)-1
                let label = weekTape?.days[weekIndex].first?.date
                weekTape=refreshed
                weekIndex=follow ? refreshed.days.count-1 : (refreshed.days.firstIndex{$0.first?.date==label} ?? 0)
            }
            weekMessage=message
            nextWeekCheck=Date().addingTimeInterval(1800)
            weekUpdating=false
        }
    }
    @OrbitState private var updating = false
    @OrbitState private var syncMessage = "Daily closes"
    @OrbitState private var nextCheck = Date.distantPast
    func syncHistory() {
        guard !updating else {return}
        updating=true
        Task {
            let (message,refreshed)=await updateHistory(hourly:false)
            if let refreshed {
                let follow = dailyTape.days.isEmpty || dailyIndex == dailyTape.days.count-1
                dailyTape=refreshed
                dailyIndex=follow ? dailyTape.days.count-1 : min(dailyIndex,dailyTape.days.count-1)
            }
            syncMessage=message
            nextCheck=Date().addingTimeInterval(1800)
            updating=false
        }
    }
    @StateObject private var live = LiveMonitor()
    @OrbitState private var choice = ""
    @OrbitState private var limit = 10
    @OrbitState private var correlation = false
    @OrbitState private var setup = false
    @OrbitState private var play = false
    @OrbitState private var now = Date()
    init(tape:Tape, links:Bool=false, count:Int=10) {
        _dailyTape=State(initialValue:tape)
        _dailyIndex=State(initialValue:max(0,tape.days.count-1))
        let week=try? Tape(hourly:true)
        _weekTape=State(initialValue:week)
        _weekIndex=State(initialValue:max(0,(week?.days.count ?? 0)-1))
        _correlation=State(initialValue:links)
        _limit=State(initialValue:count)
    }
    var showingReports:Bool {
        tracking && !live.demo && live.ranked(now.timeIntervalSince1970).isEmpty && !live.reports.isEmpty
    }
    var list:[Quote] {tracking ? (showingReports ? live.reported() : live.ranked(now.timeIntervalSince1970)) : ((hourly && weekTape == nil) || !tape.days.indices.contains(day) ? [] : tape.days[day])}
    var shown:[Quote] {Array(list.prefix(limit))}
    var selected:Quote? {shown.first { $0.id == choice } ?? shown.first}
    var body:some View {
        VStack(spacing:0) {
            header
            hair.frame(height:1)
            if mode == .world {
                WorldBoard(world:world)
            } else {
            HStack(spacing:0) {
                VStack(spacing:0) {
                    options
                    if let q=selected {
                        Sky(tape:tape,day:day,quotes:shown,focus:q.id,links:correlation && !tracking && day>=19) {choice=$0}
                    } else { empty }
                    legend
                }
                hair.frame(width:1)
                rail.frame(width:324).background(panel)
            }
            hair.frame(height:1)
            footer
            }
        }.background(night).foregroundStyle(.white).preferredColorScheme(.dark)
        .frame(minWidth:1050,minHeight:740)
        .onChange(of:mode){play=false;choice="";if !tracking && live.demo {live.stop()}}
        .sheet(isPresented:$setup){Setup(live:live)}
        .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { time in
            now=time
            if !live.demo && time >= nextCheck {syncHistory()}
            if !live.demo && time >= world.next {world.sync()}
            if !live.demo && time >= nextWeekCheck {syncWeek()}
            if play && mode != .world && !tracking && (!hourly || weekTape != nil) {if day<tape.days.count-1 {day+=1} else {play=false}}
        }
    }
    var header:some View {
        HStack(spacing:14) {
            Image(systemName:"circle.hexagongrid.circle").font(.system(size:31)).foregroundStyle(mint)
            Text("Market Orbit").font(.system(size:23,weight:.semibold,design:.rounded))
            Divider().frame(height:23)
            Text(tracking ? (live.demo ? "SIMULATED" : showingReports ? "UNVERIFIED" : (live.running ? "TRACKING" : "OFFLINE")) : (mode == .world ? "GLOBAL" : (hourly ? "YAHOO · 1H" : "HISTORICAL"))).font(mono(11,.bold)).tracking(1).foregroundStyle(tracking && !live.running ? coral:ice)
            Spacer()
            Picker("",selection:$mode) {
                Text("History").tag(Mode.daily)
                Text("Week · 1h").tag(Mode.week)
                Text("World").tag(Mode.world)
                Text(live.demo ? "Demo" : (live.running ? "Live •" : "Live")).tag(Mode.live)
            }.labelsHidden().pickerStyle(.segmented).frame(width:312)
            if tracking {
                if !live.running {Button("Run demo"){live.startDemo()}}
            } else if mode == .world {
                Button{world.sync()} label:{Label(world.busy ? "Syncing…" : "Sync world",systemImage:"arrow.triangle.2.circlepath")}.disabled(world.busy)
            } else {
            Button {if hourly {syncWeek()} else {syncHistory()}} label: {
                Label((hourly ? weekUpdating : updating) ? "Syncing…" : (hourly ? "Sync week" : "Sync history"),systemImage:"arrow.triangle.2.circlepath")
            }.disabled(hourly ? weekUpdating : updating).help(hourly ? weekMessage : syncMessage)
            }
            if !live.demo {Button {mode = .live; setup=true} label:{ Label("Feeds",systemImage:"slider.horizontal.3") }}
            if live.running {Button(live.demo ? "Stop demo" : "Stop"){live.stop()}.foregroundStyle(coral)}
        }.padding(.horizontal,24).frame(height:73)
    }
    var options:some View {
        HStack {
            VStack(alignment:.leading,spacing:5) {
                Text(tracking ? (live.demo ? "Verified movers · Demo" : showingReports ? "Reported prices · Unverified" : "Verified movers") : (hourly ? "Hourly leaders" : "Daily leaders")).font(.title2.bold())
                Text(tracking ? (showingReports ? "0 verified · \(list.count) matching reports · Last known prices" : "\(list.count) verified / \(live.watchedCount) watched") : "\(list.filter{$0.change>0}.count) up   ·   \(list.filter{$0.change<0}.count) down   ·   \(list.count) stocks").font(mono(12)).foregroundStyle(dim)
            }
            Spacer()
            Picker("",selection:$limit) {Text("5").tag(5); Text("10").tag(10);Text("30").tag(30)}.labelsHidden().pickerStyle(.segmented).frame(width:115)
            if !tracking {
                Picker("",selection:$correlation) {Text("Rank").tag(false);Text("Correlation").tag(true)}.labelsHidden().pickerStyle(.segmented).frame(width:177).disabled(day<19)
            }
        }.padding(.horizontal,24).padding(.top,18).padding(.bottom,4)
    }
    var empty:some View {
        VStack(spacing:15) {
            Image(systemName:"point.3.connected.trianglepath.dotted").font(.system(size:44)).foregroundStyle(ice)
            if mode == .daily {
                Text("Waiting for valid price history").font(.title2.bold())
                Button("Retry"){syncHistory()}.disabled(updating)
            } else if hourly {
                Text(weekUpdating ? "Loading hourly prices…" : "No hourly data yet").font(.title2.bold())
                Text(weekUpdating ? "Yahoo Finance · Latest five US sessions" : weekMessage).foregroundStyle(dim)
                if !weekUpdating {Button("Retry"){syncWeek()}.buttonStyle(.borderedProminent)}
            } else {
            Text(live.running ? "Awaiting agreement" : "Connect four feeds").font(.title2.bold())
            Text(live.emptyReason).foregroundStyle(dim).multilineTextAlignment(.center)
            if !live.running {Text("Run demo uses simulated quotes and writes nothing to the database.").font(.caption).foregroundStyle(ice)}
            if !live.running { Button("Configure tracking"){setup=true}.buttonStyle(.borderedProminent) }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    var legend:some View {
        HStack {
            Circle().fill(mint).frame(width:7)
            Text(correlation && !tracking && day>=19 ? "20-bar Pearson r   ·   Blue positive   /   Red negative" : (hourly ? "Open to close   ·   Bar start in ET   ·   May be delayed" : "Daily return   ·   Arrows follow descending rank"))
            Spacer()
            Text("Drag to rotate   /   Pinch to zoom")
        }.font(.system(size:12)).foregroundStyle(dim).frame(height:38).padding(.horizontal,22)
    }
    var rail:some View {
        VStack(alignment:.leading,spacing:0) {
            if let q=selected {
                VStack(alignment:.leading,spacing:7) {
                    HStack {
                        Text(q.id).font(.system(size:23,weight:.bold))
                        Spacer()
                        Text("#\(q.rank)").font(mono(14,.bold)).foregroundStyle(ice)
                    }
                    Text(q.company).foregroundStyle(dim).lineLimit(1)
                    HStack(alignment:.firstTextBaseline) {
                        Text(String(format:"$%.2f",q.close)).font(.system(size:28,weight:.medium,design:.rounded))
                        Spacer()
                        Text(q.percent).font(mono(17,.bold)).foregroundStyle(q.color)
                    }
                    if showingReports {
                        Text("Excluded from verified results").font(.caption).foregroundStyle(.orange)
                    } else if tracking {
                        let prices=live.samples[q.id] ?? []
                        if prices.count>1 {
                            Spark(prices:prices,color:q.color).frame(height:42)
                            Text((live.demo ? "SIMULATED" : "VERIFIED")+"   /   "+String(prices.count)+" QUOTES").font(mono(10)).foregroundStyle(dim)
                        } else {Text("Trend starts with the second quote").font(.caption).foregroundStyle(dim)}
                    } else {
                        let history=tape.history(q.id,day)
                        Spark(prices:history.map(\.close),color:ice).frame(height:61).padding(.vertical,6)
                        Text("CLOSE   /   \(history.count) "+(hourly ? "BARS" : "SESSIONS")).font(mono(10)).foregroundStyle(dim)
                    }
                }.padding(20)
                hair.frame(height:1)
            }
            if !shown.isEmpty {
                HStack {Text("RANK    SYMBOL");Spacer();Text("RETURN")}.font(mono(11)).foregroundStyle(dim).padding(.horizontal,20).padding(.vertical,12)
                ScrollView {
                    VStack(spacing:2) {
                        ForEach(shown) { q in
                            Button {choice=q.id} label:{
                                HStack {
                                    Text(String(format:"%02d",q.rank)).font(mono(12)).foregroundStyle(dim).frame(width:30)
                                    Text(q.id).font(mono(14,.semibold)).frame(width:58,alignment:.leading)
                                    if !tracking {Spark(prices:tape.history(q.id,day).map(\.close),color:ice.opacity(0.8)).frame(width:65,height:19)}
                                    Spacer()
                                    Text(q.percent).font(mono(13,.semibold)).foregroundStyle(q.color)
                                }.padding(.horizontal,12).frame(height:36).background(selected?.id==q.id ? ice.opacity(0.12):Color.clear,in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(.horizontal,9)
                }
            }
            if tracking {
                hair.frame(height:1)
                Text(live.demo ? "DEMO LOG  ·  SIMULATED" : "VERIFICATION LOG").font(mono(11)).foregroundStyle(dim).padding(14)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:10) {
                        if live.log.isEmpty {Text("No requests yet").foregroundStyle(dim)}
                        ForEach(Array(live.log.enumerated()),id:\.offset) { _,line in
                            Text(line).foregroundStyle(line.contains("Review") ? coral : (line.contains("Verified") ? mint:dim)).textSelection(.enabled)
                        }
                    }.font(mono(11)).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14)
                }.frame(minHeight:170)
            }
        }.frame(maxHeight:.infinity,alignment:.top)
    }
    var footer:some View {
        HStack(spacing:17) {
            if tracking {
                Text(showingReports ? "Waiting for four fresh, matching feeds" : live.status).foregroundStyle(showingReports ? Color.orange:ice).lineLimit(1)
                Spacer()
                Text(live.demo ? "Simulated · 3s sweep · No database writes" : showingReports ? "Last reported · Not saved" : "4 feeds   /   \(live.interval)s sweep   /   90s expiry").foregroundStyle(dim)
            } else if mode == .daily && dailyTape.days.isEmpty {
                Text("No valid daily graph · Live and World remain available").foregroundStyle(dim)
            } else if hourly && weekTape == nil {
                Text("Yahoo Finance  /  Regular session  /  Eastern time").foregroundStyle(dim)
                Spacer()
            } else {
                Button {if !play && day==tape.days.count-1 {day=0};play.toggle()} label:{Image(systemName:play ? "pause.fill":"play.fill")}.foregroundStyle(mint).help("Replay sessions")
                Button {play=false;day-=1} label:{Image(systemName:"chevron.left")}.disabled(day==0)
                Text(hourly ? tape.days[day][0].date+" ET" : dayLabel(tape.days[day][0].date)).font(mono(14,.semibold)).frame(width:hourly ? 180 : 112)
                Button {play=false;day+=1} label:{Image(systemName:"chevron.right")}.disabled(day==tape.days.count-1)
                if tape.days.count>1 {
                    Slider(value:Binding(get:{ Double(day) },set:{play=false;day=min(tape.days.count-1,max(0,Int($0)))}),in:0...Double(tape.days.count-1),step:1).tint(mint)
                }
                Text("\(day+1) / \(tape.days.count)").font(mono(12)).foregroundStyle(dim)
                Text((hourly ? weekUpdating : updating) ? "Updating…" : (hourly ? weekMessage : syncMessage)).lineLimit(1).frame(maxWidth:280).foregroundStyle(dim).help(hourly ? weekMessage : syncMessage)
                Button("Latest"){day=tape.days.count-1;play=false}.foregroundStyle(ice)
            }
        }.buttonStyle(.plain).padding(.horizontal,25).frame(height:61)
    }
}

@main @MainActor
class MarketApp:NSObject, NSApplicationDelegate {
    var window:NSWindow!
    static func main() {
        if CommandLine.arguments.contains("--check") {
            Task { @MainActor in
            do {
                let tape=try Tape()
                _ = try Tape(hourly:true)
                try testGraphInput()
                try await testFeeds()
                try await testMoverPlot()
                try await testPartialReports()
                try await testRejectedResponses()
                let markets=try await WorldData.load(cached:true)
                guard markets.search("",scope:1).count==40,markets.search("",scope:2).count==16,
                      markets.search("Tokyo technology").map(\.symbol)==["6758.T"],
                      markets.search("dell").map(\.symbol)==["DELL"],
                      markets.search("HKEX",scope:1).count==5,
                      markets.search("finance",scope:1).count==5,
                      markets.search("0700.hk").map(\.symbol)==["0700.HK"],
                      markets.search("DELL",scope:2).isEmpty else {throw FeedError("Market search")}
                print("World search passed · 40 stocks, 16 indices, mixed terms and category filters")
                guard tape.days.allSatisfy({day in zip(day,day.dropFirst()).allSatisfy{$0.change >= $1.change}}) else {throw FeedError("Rank order")}
                print("Tested \(tape.days.count) sessions and all four feed parsers")
                exit(0)
            } catch {print(error);exit(1)}
            }
            dispatchMain()
        }
        let app=NSApplication.shared
        let delegate=MarketApp()
        app.delegate=delegate
        app.setActivationPolicy(.regular)
        withExtendedLifetime(delegate){app.run()}
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        do {
            let tape=(try? Tape()) ?? Tape(empty:())
            let args=CommandLine.arguments
            let root=Dashboard(tape:tape,links:args.contains("--links"),count:args.contains("--all") ? 30:10)
            let host=NSHostingView(rootView:root)
            let rect=NSRect(x:0,y:0,width:1240,height:850)
            window=NSWindow(contentRect:rect,styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            window.title="Market Orbit"
            window.appearance=NSAppearance(named:.darkAqua)
            window.contentView=host
            window.center()
            if let idx=args.firstIndex(of:"--preview"),idx+1<args.count {
                host.frame=rect
                host.layoutSubtreeIfNeeded()
                guard let rep=host.bitmapImageRepForCachingDisplay(in:rect) else {throw FeedError("No preview")}
                host.cacheDisplay(in:rect,to:rep)
                try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:args[idx+1]))
                exit(0)
            }
            let menu=NSMenu(), top=NSMenuItem(), sub=NSMenu()
            menu.addItem(top);top.submenu=sub
            sub.addItem(withTitle:"Quit Market Orbit",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
            let edit=NSMenuItem(), edits=NSMenu(title:"Edit")
            menu.addItem(edit);edit.submenu=edits
            for (name,key,action) in [("Copy","c","copy:"),("Paste","v","paste:"),("Select All","a","selectAll:")] {
                edits.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
            }
            NSApp.mainMenu=menu
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps:true)
        } catch {
            if CommandLine.arguments.contains("--check") || CommandLine.arguments.contains("--preview") {print(error);exit(1)}
            let alert=NSAlert(error:error)
            alert.informativeText="Keep Market Orbit beside futures.sqlite3 and rebuild with Open_Orbit.command."
            alert.runModal(); NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {true}
}
