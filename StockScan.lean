import Lean

namespace StockScan

structure Config where
  database : String
  cutoff : String
  draws : Nat
  seed : Nat

inductive Stage where
  | scan
  | fit (rows : String)
  | done (report : String)
  | failed (message : String)

private def rank : Stage → Nat
  | .scan => 2
  | .fit _ => 1
  | .done _ | .failed _ => 0

private def invoke (label cmd : String) (args : Array String)
    (input : Option String := none) : IO String := do
  let out ← IO.Process.output {cmd := cmd, args := args} input
  if out.exitCode != 0 then
    throw <| IO.userError s!"{label}: {out.stderr}"
  return out.stdout

-- Every transition decreases rank. Both terminal states stop the traversal.
def run (cfg : Config) (stage : Stage) : IO UInt32 := do
  match stage with
  | .scan =>
    let result ← try
      let sql ← IO.FS.readFile "stock_scan.sql"
      let prefixSql := s!"WITH cutoff(as_of) AS (VALUES ('{cfg.cutoff.replace "'" "''"}')) "
      let rows ← invoke "SQLite scan" "sqlite3"
        #["-readonly", "-json", cfg.database, prefixSql ++ sql]
      pure (Except.ok rows : Except String String)
    catch e => pure (.error (toString e))
    match result with
    | .error msg => run cfg (.failed msg)
    | .ok rows =>
      if rows.trimAscii.isEmpty || rows.trimAscii.toString == "[]" then
        run cfg (.failed "No paired stock returns for the selected session.")
      else
        run cfg (.fit rows)
  | .fit rows =>
    let result ← try
      let report ← invoke "SciPy fit and save" "python3"
        #["stock_scan.py", cfg.database, toString cfg.draws, toString cfg.seed] (some rows)
      pure (Except.ok report : Except String String)
    catch e => pure (.error (toString e))
    match result with
    | .ok report => run cfg (.done report)
    | .error msg => run cfg (.failed msg)
  | .done report =>
    IO.print report
    return 0
  | .failed msg =>
    IO.eprintln msg
    return 1
termination_by rank stage
decreasing_by all_goals simp [rank]

private def validDate (s : String) : Bool := Id.run do
  let [ys, ms, ds] := s.splitOn "-" | return false
  unless ys.length == 4 && ms.length == 2 && ds.length == 2 do return false
  let some y := ys.toNat? | return false
  let some m := ms.toNat? | return false
  let some d := ds.toNat? | return false
  let leap := y % 400 == 0 || (y % 4 == 0 && y % 100 != 0)
  let days : Array Nat := #[31, if leap then 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  return m >= 1 && m <= 12 && d >= 1 && d <= days[m - 1]?.getD 0

def cli (args : List String) : IO UInt32 := do
  if let [db, date, n, s] := args then
    if let some draws := n.toNat? then
      if let some seed := s.toNat? then
        if validDate date && draws > 0 && seed < 4294967296 then
          return ← run ⟨db, date, draws, seed⟩ .scan
  IO.eprintln "Usage: lean --run StockScan.lean DATABASE YYYY-MM-DD POSITIVE_DRAWS UINT32_SEED"
  return 2

end StockScan

def main := StockScan.cli
