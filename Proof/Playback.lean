/- The transport sends observations. Only the reducer authorizes a Jellyfin report.
   Each accepted load owns one instance. A stale input cannot affect a newer load. -/
inductive Phase where
  | opening | playing | previewing | seeking | closed
  deriving DecidableEq, Repr
inductive Event where
  | firstFrame | heartbeat | preview | cancel | seek | landed | close
  deriving DecidableEq, Repr
inductive Report where
  | none | start | progress | stop
  deriving DecidableEq, Repr
abbrev Step := Phase × Report

def advance (q : Phase) (e : Event) (current : Bool) : Step :=
  if !current then (q, .none) else
  match q, e with
  | .closed, _ => (.closed, .none)
  | .opening, .firstFrame => (.playing, .start)
  | .opening, .close => (.closed, .none)
  | _, .close => (.closed, .stop)
  | .playing, .heartbeat => (.playing, .progress)
  | .playing, .preview => (.previewing, .none)
  | .previewing, .cancel => (.playing, .none)
  | .playing, .seek | .previewing, .seek => (.seeking, .none)
  | .seeking, .landed => (.playing, .progress)
  | s, _ => (s, .none)

theorem stale (q : Phase) (e : Event) : advance q e false = (q, .none) := by rfl
theorem startsExactly (q : Phase) (e : Event) (c : Bool) :
    (advance q e c).2 = .start ↔ c = true ∧ q = .opening ∧ e = .firstFrame := by
  cases q <;> cases e <;> cases c <;> decide
theorem endsExactly (q : Phase) (e : Event) (c : Bool) :
    (advance q e c).2 = .stop ↔ c = true ∧ e = .close ∧ q ≠ .opening ∧ q ≠ .closed := by
  cases q <;> cases e <;> cases c <;> decide
theorem progressesExactly (q : Phase) (e : Event) (c : Bool) :
    (advance q e c).2 = .progress ↔ c = true ∧
      ((q = .playing ∧ e = .heartbeat) ∨ (q = .seeking ∧ e = .landed)) := by
  cases q <;> cases e <;> cases c <;> decide
theorem normalSession :
    [advance .opening .firstFrame true, advance .playing .preview true,
     advance .previewing .seek true, advance .seeking .landed true, advance .playing .close true] =
    [(.playing, .start), (.previewing, .none), (.seeking, .none), (.playing, .progress), (.closed, .stop)] := by
  decide
theorem directJump : advance .playing .seek true = (.seeking, .none) := by rfl

theorem beforeStart (e : Event) (c : Bool) :
    (advance .opening e c).2 = .none ∨ (advance .opening e c).2 = .start := by
  cases e <;> cases c <;> decide
theorem noSpeculation (q : Phase) (e : Event) (c : Bool)
    (h : (advance q e c).2 = .progress) :
    c = true ∧ ((q = .playing ∧ e = .heartbeat) ∨ (q = .seeking ∧ e = .landed)) := by
  cases q <;> cases e <;> cases c <;> revert h <;> decide
theorem cancels : advance .previewing .cancel true = (.playing, .none) := by rfl

abbrev Input := Event × Bool
def run (q : Phase) : List Input → Phase × List Report
  | [] => (q, [])
  | (e,c)::xs =>
    let (p,r) := advance q e c
    let (last,rs) := run p xs
    (last, if r = .none then rs else r :: rs)

theorem closedForever (xs : List Input) : run .closed xs = (.closed, []) := by
  induction xs with
  | nil => rfl
  | cons h t ih =>
    rcases h with ⟨e, c⟩
    cases c <;> cases e <;> simp [run, advance, ih]

theorem stopCloses (q : Phase) (e : Event) (c : Bool)
    (h : (advance q e c).2 = .stop) : (advance q e c).1 = .closed := by
  cases q <;> cases e <;> cases c <;> revert h <;> decide

theorem singleStop (q : Phase) (xs : List Input) :
    ((run q xs).2.count .stop) ≤ 1 := by
  induction xs generalizing q with
  | nil => simp [run]
  | cons h t ih =>
    rcases h with ⟨e, c⟩
    generalize hstep : advance q e c = s
    rcases s with ⟨p,r⟩
    have only := stopCloses q e c
    rw [hstep] at only
    cases r
    · simpa [run, hstep] using ih p
    · simpa [run, hstep, List.count_cons] using ih p
    · simpa [run, hstep, List.count_cons] using ih p
    · have hp : p = .closed := only rfl
      subst p
      simp [run, hstep, closedForever]

/- Back changes one local layer. UIKit owns the depth of the enclosing stack. -/
inductive Surface where
  | system | tabs | content | detail | player | controls | scrub | options | failure
  deriving DecidableEq, Repr
def back : Surface → Surface
  | .system | .tabs => .system
  | .content => .tabs
  | .detail => .content
  | .player => .detail
  | .controls => .player
  | .scrub | .options => .controls
  | .failure => .detail
def depth : Surface → Nat
  | .system => 0
  | .tabs => 1
  | .content => 2
  | .detail => 3
  | .player | .failure => 4
  | .controls => 5
  | .scrub | .options => 6
theorem oneLayer (s : Surface) : depth (back s) = depth s - 1 := by cases s <;> decide
theorem exactDestinations :
    [back .player, back .controls, back .scrub, back .options, back .failure,
     back .detail, back .content, back .tabs] =
    [.detail, .player, .controls, .controls, .detail, .content, .tabs, .system] := by decide
theorem escape (s : Surface) : back (back (back (back (back (back s))))) = .system := by
  cases s <;> decide

/- The order here defines the ABI. Every value must occur at its own index.
   Both Swift and C are printed below from these exact lists. -/
def phases : List Phase := [.opening, .playing, .previewing, .seeking, .closed]
def events : List Event := [.firstFrame, .heartbeat, .preview, .cancel, .seek, .landed, .close]
def reports : List Report := [.none, .start, .progress, .stop]
def surfaces : List Surface := [.system, .tabs, .content, .detail, .player, .controls, .scrub, .options, .failure]
def values (q : Phase) (e : Event) (c : Bool) : Nat × Nat :=
  let (p,r) := advance q e c
  (phases.idxOf p, reports.idxOf r)
theorem encoding (p : Phase) (e : Event) (r : Report) (s : Surface) :
    phases[phases.idxOf p]? = some p ∧ events[events.idxOf e]? = some e ∧
    reports[reports.idxOf r]? = some r ∧ surfaces[surfaces.idxOf s]? = some s := by
  exact ⟨by cases p <;> decide, by cases e <;> decide, by cases r <;> decide, by cases s <;> decide⟩

def table : List (List (List (Nat × Nat))) := phases.map fun q =>
  events.map fun e => [values q e false, values q e true]
theorem cell (q : Phase) (e : Event) (c : Bool) :
    ((table[phases.idxOf q]?.getD [])[events.idxOf e]?.getD [])[c.toNat]? = some (values q e c) := by
  cases q <;> cases e <;> cases c <;> decide
def backTable := surfaces.map (fun x => surfaces.idxOf (back x))
theorem backCell (s : Surface) :
    backTable[surfaces.idxOf s]? = some (surfaces.idxOf (back s)) := by cases s <;> decide

def csv (xs : List String) : String := String.intercalate ", " xs
def braces (xs : List String) := "{" ++ csv xs ++ "}"
def pair (n : Nat × Nat) := braces [toString n.1, toString n.2]
def notice := "// Generated by Proof/Playback.lean. Run Proof/check --write to regenerate.\n"
def cSource := notice ++
  "static const FoyerStep steps[][7][2] = {\n    " ++ String.intercalate ",\n    "
    (table.map fun row => braces (row.map fun col => braces (col.map pair))) ++
  "\n};\nstatic const uint8_t previous[] = " ++ braces (backTable.map toString) ++ ";\n"
def swiftEnum [Repr α] (name : String) (items : List α) :=
  "enum " ++ name ++ ": UInt8, Sendable {\n    case " ++
    csv (items.map fun i => (reprStr i).splitOn "." |>.getLast?.getD "") ++ "\n}\n"
def swiftSource := notice ++ swiftEnum "Phase" phases ++ swiftEnum "Event" events ++
  swiftEnum "Report" reports ++ swiftEnum "Surface" surfaces
def main (args : List String) : IO Unit := do
  if args == ["swift"] then IO.print swiftSource
  else if args == ["cells"] then
    for row in table do
      for col in row do
        for (p,r) in col do IO.println s!"{p} {r}"
    for b in backTable do IO.println b
  else IO.print cSource
