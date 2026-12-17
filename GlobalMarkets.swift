import SwiftUI
import Foundation

struct IndexPoint:Decodable,Identifiable {
    let t:Double, p:Double, date:String
    var id:Double {t}
    var price:String {p.formatted(.number.precision(.fractionLength(2)))}
}
struct MarketIndex:Decodable,Identifiable {
    let city,name,symbol,zone,error,exchange,sector,unit:String
    var stock:Bool {!exchange.isEmpty}
    var searchable:String {[city,name,symbol,exchange,sector,unit].joined(separator:" ")}
    let hours,days:[IndexPoint]
    var id:String {symbol}
    var move:Double? {
        guard days.count >= 2 else {return nil}
        return 100*(days.last!.p/days[days.count-2].p-1)
    }
    var percent:String {move.map{String(format:"%+.2f%%",$0)} ?? "—"}
    var tint:Color {guard let move,move != 0 else {return dim};return move>0 ? mint:coral}
    func local(_ point:IndexPoint, daily:Bool=false) -> String {
        let f=DateFormatter()
        f.locale=Locale(identifier:"en_GB")
        f.timeZone=TimeZone(identifier:zone)
        f.dateFormat=daily ? "d MMM" : "d MMM  HH:mm"
        return f.string(from:Date(timeIntervalSince1970:point.t))
    }
}
struct WorldData:Decodable {
    let markets:[MarketIndex],notice:String
    func search(_ filter:String,scope:Int=0) -> [MarketIndex] {
        let terms=filter.split(whereSeparator:{$0.isWhitespace}).map(String.init)
        return markets.filter{ item in
            (scope==0 || (scope==1 ? item.stock : !item.stock)) &&
            terms.allSatisfy{item.searchable.localizedCaseInsensitiveContains($0)}
        }
    }
    static func load(cached:Bool) async throws -> WorldData {
        try await Task.detached {
            let job=Process(),pipe=Pipe()
            job.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
            job.arguments=[orbitRoot.appendingPathComponent("global_markets.py").path,"--stocks"]+(cached ? ["--cached"]:[])
            job.standardOutput=pipe
            try job.run()
            let data=pipe.fileHandleForReading.readDataToEndOfFile()
            job.waitUntilExit()
            guard job.terminationStatus==0 else {throw FeedError("Index sync failed")}
            return try JSONDecoder().decode(WorldData.self,from:data)
        }.value
    }
}
@MainActor final class WorldMonitor:ObservableObject {
    @Published var data=WorldData(markets:[],notice:"")
    @Published var busy=false
    @Published var message=""
    var next=Date.distantPast
    func sync(){
        guard !busy else {return}
        busy=true
        Task {
            if data.markets.isEmpty,let cache=try? await WorldData.load(cached:true){data=cache}
            do {
                data=try await WorldData.load(cached:false)
                let total=data.markets.filter{!$0.hours.isEmpty && !$0.days.isEmpty && $0.error.isEmpty}.count
                message=data.notice.isEmpty ? "\(total) / \(data.markets.count) markets complete" : data.notice
            } catch {message="Sync failed · showing saved data"}
            next=Date().addingTimeInterval(1800)
            busy=false
        }
    }
}
struct WorldBoard:View {
    @ObservedObject var world:WorldMonitor
    @OrbitState private var selection="^NYA"
    @OrbitState private var daily=false
    @OrbitState private var filter=""
    @OrbitState private var scope=0
    var matches:[MarketIndex] {world.data.search(filter,scope:scope)}
    var selectedID:String? {matches.first(where:{$0.id==selection})?.id ?? matches.first?.id}
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:10) {
                    Text("World markets").font(.title2.bold())
                    Picker("",selection:$scope){
                        Text("All").tag(0)
                        Text("Stocks · 40").tag(1)
                        Text("Indices · 16").tag(2)
                    }.labelsHidden().pickerStyle(.segmented)
                    TextField("Company, code, city, sector or exchange",text:$filter).textFieldStyle(.roundedBorder)
                    HStack {Text("RESULTS  "+String(matches.count));Spacer();Text("DAILY CHANGE")}.foregroundStyle(dim).font(mono(10))
                    ScrollView {
                        LazyVStack(spacing:3) {
                            ForEach(matches){m in
                                Button{selection=m.id} label:{
                                    HStack {
                                        VStack(alignment:.leading,spacing:4){
                                            Text(m.stock ? m.symbol : m.city).font(.system(size:15,weight:.semibold))
                                            Text(m.name).font(.system(size:12)).foregroundStyle(dim).lineLimit(1)
                                        }
                                        Spacer()
                                        Spark(prices:m.hours.map(\.p),color:m.tint).frame(width:60,height:23)
                                        Text(m.percent).font(mono(13,.bold)).foregroundStyle(m.tint).frame(width:77,alignment:.trailing)
                                    }.padding(10).background(m.id==selectedID ? ice.opacity(0.13):Color.clear,in:RoundedRectangle(cornerRadius:8)).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }.padding(18).frame(width:355).background(panel)
                hair.frame(width:1)
                if let market=matches.first(where:{$0.id==selection}) ?? matches.first {
                    details(market)
                } else {
                    Text(world.busy ? "Loading markets…" : "No matching markets").frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            hair.frame(height:1)
            HStack {
                Text("Yahoo Finance  ·  Local exchange time  ·  Prices may be delayed")
                Spacer()
                Text(world.busy ? "Updating markets…" : world.message).foregroundStyle(ice)
            }.font(mono(11)).foregroundStyle(dim).padding(20)
        }
    }
    func details(_ m:MarketIndex) -> some View {
        let series=daily ? m.days:m.hours
        return VStack(alignment:.leading,spacing:15) {
            HStack {
                Text(m.city.uppercased()+"   /   "+m.symbol).font(mono(12,.bold)).foregroundStyle(ice)
                Spacer()
                Picker("",selection:$daily){Text("Hourly").tag(false);Text("Daily").tag(true)}.labelsHidden().pickerStyle(.segmented).frame(width:160)
            }
            if m.stock {Text(m.exchange+"   ·   "+m.sector).font(mono(12)).foregroundStyle(dim)}
            Text(m.name).font(.system(size:28,weight:.semibold,design:.rounded))
            HStack(alignment:.firstTextBaseline){
                Text(series.last?.price ?? "—").font(mono(30,.semibold))
                Text(m.unit).foregroundStyle(dim)
                Spacer()
                Text("Daily").foregroundStyle(dim)
                Text(m.percent).font(mono(17,.bold)).foregroundStyle(m.tint)
            }
            if !m.error.isEmpty {Text(m.error+" · Showing available data").foregroundStyle(coral)}
            if let last=series.last {
                Text("Latest bar   "+m.local(last,daily:daily)+"   ·   "+m.zone).font(mono(12)).foregroundStyle(dim)
                IndexChart(index:m,points:series,daily:daily).id(m.id+String(daily))
                hair.frame(height:1)
                HStack {
                    Text("SESSION");Spacer();Text(m.stock ? "PRICE · "+m.unit : "LAST POINTS").frame(width:130,alignment:.trailing)
                    Text("CHANGE").frame(width:110,alignment:.trailing)
                }.font(mono(11)).foregroundStyle(dim)
                ForEach(m.days.indices.reversed(),id:\.self){i in
                    HStack {
                        Text(m.days[i].date)
                        Spacer()
                        Text(m.days[i].price).frame(width:130,alignment:.trailing)
                        if i>0 {
                            let delta=100*(m.days[i].p/m.days[i-1].p-1)
                            Text(String(format:"%+.2f%%",delta)).foregroundStyle(delta>0 ? mint : (delta<0 ? coral:dim)).frame(width:110,alignment:.trailing)
                        } else {Text("—").frame(width:110,alignment:.trailing)}
                    }.font(mono(13))
                }
            } else {
                Spacer()
                Text(world.busy ? "Requesting Yahoo Finance bars…" : "No bars available for this interval.").foregroundStyle(dim)
                Spacer()
            }
        }.padding(26).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
    }
}
struct IndexChart:View {
    let index:MarketIndex,points:[IndexPoint],daily:Bool
    @OrbitState private var cursor:Int?=nil
    var body: some View {
        let p=points[min(cursor ?? points.count-1,points.count-1)]
        let color=points.last!.p >= points.first!.p ? mint:coral
        VStack(spacing:9){
            HStack {
                Text(index.local(p,daily:daily)+"    "+p.price+" "+index.unit).foregroundStyle(color)
                Spacer()
                Text("\(points.count) bars").foregroundStyle(dim)
            }.font(mono(12))
            GeometryReader {g in
                Canvas{ctx,size in
                    let values=points.map(\.p),lo=values.min()!,hi=values.max()!
                    let step=size.width/Double(max(1,points.count-1))
                    var path=Path()
                    for (i,item) in points.enumerated(){
                        let x=Double(i)*step, y=5+(size.height-10)*(hi-item.p)/max(0.00001,hi-lo)
                        let pos=CGPoint(x:x,y:y)
                        if i==0 || item.date != points[i-1].date || item.id==p.id {
                            var rule=Path();rule.move(to:CGPoint(x:x,y:0));rule.addLine(to:CGPoint(x:x,y:size.height))
                            ctx.stroke(rule,with:.color(item.id==p.id ? dim:hair),lineWidth:1)
                        }
                        if i==0 {path.move(to:pos)} else {path.addLine(to:pos)}
                        if item.id==p.id || daily {ctx.fill(Path(ellipseIn:CGRect(x:x-3,y:y-3,width:6,height:6)),with:.color(color))}
                    }
                    ctx.stroke(path,with:.color(color),lineWidth:2)
                }.contentShape(Rectangle()).onContinuousHover{phase in
                    if case .active(let point)=phase {
                        cursor=max(0,min(points.count-1,Int((point.x/max(g.size.width,1)*Double(points.count-1)).rounded())))
                    } else {cursor=nil}
                }
            }.frame(minHeight:80)
            HStack {Text(index.local(points.first!,daily:true));Spacer();Text(index.local(points.last!,daily:true))}.font(mono(11)).foregroundStyle(dim)
        }.padding(.vertical,5)
    }
}
