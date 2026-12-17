import Foundation
import SQLite3

let orbitRoot = Bundle.main.bundleURL.deletingLastPathComponent()

func sessionDate(_ epoch:Double) -> String {
    let fmt = DateFormatter()
    fmt.locale = Locale(identifier:"en_US_POSIX")
    fmt.timeZone = TimeZone(identifier:"America/New_York")
    fmt.dateFormat = "yyyy-MM-dd"
    return fmt.string(from:Date(timeIntervalSince1970:epoch))
}

func saveObservation(_ q:Quote, epoch:Double, previous:Double, source:String,
                     database:URL = orbitRoot.appendingPathComponent("futures.sqlite3")) throws {
    let age=Date().timeIntervalSince1970-epoch
    guard source=="Four verified feeds",validUSSymbol(q.id),!DemoFeed.symbols.contains(q.id),
          q.close.isFinite,q.close>0,previous.isFinite,previous>0,
          q.change.isFinite,q.change == (q.close-previous)/previous*100,
          (-5...90).contains(age) else {throw FeedError("Unsafe observation blocked")}
    var db:OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(database.path,&db,SQLITE_OPEN_READWRITE,nil) == SQLITE_OK else {throw FeedError("Cannot open database")}
    sqlite3_busy_timeout(db,500)
    let sql = """
    INSERT INTO stock_live_daily(symbol,trade_date,source,observed_epoch,price,previous_close)
    VALUES(?,?,?,?,?,?)
    ON CONFLICT(symbol,trade_date,source) DO UPDATE SET
    observed_epoch=excluded.observed_epoch,price=excluded.price,previous_close=excluded.previous_close
    WHERE excluded.observed_epoch > stock_live_daily.observed_epoch
    """
    var stmt:OpaquePointer?
    defer {sqlite3_finalize(stmt)}
    guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK else {throw FeedError("Daily storage unavailable")}
    let transient = unsafeBitCast(-1,to:sqlite3_destructor_type.self)
    sqlite3_bind_text(stmt,1,q.id,-1,transient)
    sqlite3_bind_text(stmt,2,sessionDate(epoch),-1,transient)
    sqlite3_bind_text(stmt,3,source,-1,transient)
    sqlite3_bind_double(stmt,4,epoch)
    sqlite3_bind_double(stmt,5,q.close)
    sqlite3_bind_double(stmt,6,previous)
    guard sqlite3_step(stmt)==SQLITE_DONE else {throw FeedError("Could not save quote")}
}

func updateHistory(hourly:Bool) async -> (String,Tape?) {
    await Task.detached {
        let job = Process(), pipe = Pipe()
        job.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        job.arguments = [orbitRoot.appendingPathComponent(hourly ? "hourly_update.py" : "daily_update.py").path]
        job.standardOutput = pipe
        job.standardError = pipe
        do {
            try job.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            job.waitUntilExit()
            guard job.terminationStatus==0 else {return ("Update skipped · saved data retained",nil)}
            let message=String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            return (String(message.prefix(100)),try Tape(hourly:hourly))
        } catch {return ("History update unavailable",nil)}
    }.value
}
