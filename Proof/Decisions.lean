/- The player uses the tables generated here. No Lean runtime ships. -/

/- A viewer needs all four positive facts. Unknown policy is not permission. -/
def allowCopy (enabled playback download unrestricted : Bool) : Bool :=
  enabled && playback && download && unrestricted

theorem copy_requires_all (e p d u : Bool) :
    allowCopy e p d u = true ↔ e = true ∧ p = true ∧ d = true ∧ u = true := by
  simp [allowCopy, and_assoc]

theorem scheduled_viewer_never_offline (e p d : Bool) :
    allowCopy e p d false = false := by simp [allowCopy]

inductive Report where
  | stopAndSignIn | waitForPicture | retry | ask | send
deriving Repr, DecidableEq

def report (viewer settled reachable unchanged : Bool) : Report :=
  if !viewer then .stopAndSignIn
  else if !settled then .waitForPicture
  else if !reachable then .retry
  else if !unchanged then .ask
  else .send

/- A link can be remote to Jellyfin and still be served by Jellyfin.
   Foyer never opens the link itself. This table is evaluated after
   normalizing the source flags, before any stream is opened. -/
def staticRoute (http file remote dynamic : Bool) : Bool :=
  !dynamic && (http || (file && !remote))

theorem remote_iff_static_http (h f d : Bool) :
    staticRoute h f true d = true ↔ d = false ∧ h = true := by
  simp [staticRoute]

theorem dynamic_never_static (h f r : Bool) :
    staticRoute h f r true = false := by
  simp [staticRoute]

theorem unknown_protocol_never_static (r d : Bool) :
    staticRoute false false r d = false := by
  simp [staticRoute]

theorem local_file_static (h : Bool) :
    staticRoute h true false false = true := by
  simp [staticRoute]

def inWindow (allowed valid started beforeEnd : Bool) : Bool :=
  allowed && valid && started && beforeEnd

/- Admission at Watch. The phone needs an idle screen. Losing eligibility
   while verifying the item invalidates the first check. -/
def startAllowed (permission viewer idle edition : Bool) : Bool :=
  inWindow permission viewer idle edition

theorem start_requires_all (p v i e : Bool) :
    startAllowed p v i e = true ↔ p ∧ v ∧ i ∧ e := by
  simp [startAllowed, inWindow, and_assoc]

theorem busy_rejects_start (p v e : Bool) : startAllowed p v false e = false := by
  simp [startAllowed, inWindow]

theorem a_lost_condition_blocks_commit (before p v i e : Bool)
    (changed : ¬ (p ∧ v ∧ i ∧ e)) :
    (before && startAllowed p v i e) = false := by
  cases before
  · rfl
  · simpa [startAllowed, inWindow, and_assoc] using changed

def inScene (edition credit started beforeEnd : Bool) : Bool :=
  inWindow edition credit started beforeEnd

def canSkip (start finish duration time : Int) : Bool :=
  inWindow (decide (0 ≤ start)) (decide (finish < duration))
           (decide (start ≤ time)) (decide (time < finish))

theorem skip_lands_before_end (a b duration t : Int) :
    canSkip a b duration t = true ↔ 0 ≤ a ∧ a ≤ t ∧ t < b ∧ b < duration := by
  simp only [canSkip, inWindow, Bool.and_eq_true, decide_eq_true_eq]
  omega

theorem cannot_repeat_same_skip (a b duration : Int) : canSkip a b duration b = false := by
  simp [canSkip, inWindow]

theorem send_iff (v s r u : Bool) :
    report v s r u = .send ↔ v ∧ s ∧ r ∧ u := by
  cases v <;> cases s <;> cases r <;> cases u <;> decide

theorem a_different_viewer_stops (s r u : Bool) :
    report false s r u = .stopAndSignIn := by rfl

theorem preview_never_writes (v r u : Bool) :
    report v false r u ≠ .send := by cases v <;> simp [report]

theorem another_place_requires_choice :
    report true true true false = .ask := by rfl

theorem any_missing_credit_hides (e a b : Bool) : inScene e false a b = false := by
  simp [inScene, inWindow]

theorem a_different_cut_hides (c a b : Bool) : inScene false c a b = false := by rfl

theorem visible_exactly_inside (edition credit : Bool) (start finish t : Nat) :
    inScene edition credit (decide (start ≤ t)) (decide (t < finish)) = true ↔
      edition ∧ credit ∧ start ≤ t ∧ t < finish := by
  simp [inScene, inWindow, and_assoc]

theorem two_adjacent_spans_never_overlap (a b c t : Nat) :
    ¬ (inScene true true (decide (a ≤ t)) (decide (t < b)) ∧
       inScene true true (decide (b ≤ t)) (decide (t < c))) := by
  simp only [visible_exactly_inside]
  omega

/-- Swift packs the arguments into this index. The print loop enumerates
    all sixteen values in increasing order from zero. -/
def key (a b c d : Bool) : Nat := a.toNat * 8 + b.toNat * 4 + c.toNat * 2 + d.toNat

def fromIndex (f : Bool → Bool → Bool → Bool → α) (n : Nat) :=
  f (n.testBit 3) (n.testBit 2) (n.testBit 1) (n.testBit 0)

theorem table_agrees (a b c d : Bool) :
    key a b c d < 16 ∧ fromIndex report (key a b c d) = report a b c d ∧
    fromIndex inScene (key a b c d) = inScene a b c d := by
  cases a <;> cases b <;> cases c <;> cases d <;> decide

def reportName : Report → String
  | .stopAndSignIn => "stopAndSignIn"
  | .waitForPicture => "waitForPicture"
  | .retry => "retry"
  | .ask => "ask"
  | .send => "send"

/- A single playback has one start, then heartbeats, then a stop.
   After sending the stop the server may have committed it even if no
   response arrived. We only read until we know the outcome. Correcting a
   contested position is a separate, explicit choice. -/
inductive Phase where
  | ready | playing | checking | correcting | finished | revoked
deriving Repr, DecidableEq

inductive Event where
  | began | sentStop | noReceipt | keepLocal | verified | revoke
deriving Repr, DecidableEq

inductive Action where
  | start | progress | stop | inspect | correct | ignore
deriving Repr, DecidableEq

def step (p : Phase) (e : Event) : Phase :=
  match p, e with
  | .revoked, _ => .revoked
  | .finished, _ => .finished
  | _, .revoke => .revoked
  | .ready, .began => .playing
  | .playing, .sentStop => .checking
  | .checking, .noReceipt => .playing
  | .checking, .keepLocal => .correcting
  | .checking, .verified => .finished
  | .correcting, .sentStop => .checking
  | _, _ => p

def action (p : Phase) (closing : Bool) : Action :=
  match p with
  | .ready => .start
  | .playing => if closing then .stop else .progress
  | .checking => .inspect
  | .correcting => .correct
  | .finished | .revoked => .ignore

def run (p : Phase) (history : List Event) : Phase := history.foldl step p

theorem irrevocable (p : Phase) (h : p = .finished ∨ p = .revoked)
    (history : List Event) (close : Bool) :
    action (run p history) close = .ignore := by
  induction history generalizing p with
  | nil => rcases h with rfl | rfl <;> rfl
  | cons e rest ih =>
    apply ih (step p e)
    rcases h with rfl | rfl <;> cases e <;> decide

theorem no_duplicate_start (p : Phase) (h : p ≠ .ready)
    (history : List Event) (close : Bool) :
    action (run p history) close ≠ .start := by
  induction history generalizing p with
  | nil => cases p <;> cases close <;> first | contradiction | decide
  | cons e rest ih =>
    apply ih (step p e)
    cases p <;> cases e <;> first | contradiction | decide

theorem correction_needs_choice (p : Phase) (h : p ≠ .correcting)
    (history : List Event) (absent : Event.keepLocal ∉ history) (close : Bool) :
    action (run p history) close ≠ .correct := by
  induction history generalizing p with
  | nil => cases p <;> cases close <;> first | contradiction | decide
  | cons e rest ih =>
    simp at absent
    have ne := absent.1
    apply ih (step p e) _ absent.2
    cases p <;> cases e <;> first | contradiction | decide

theorem wait_before_retry (close : Bool) :
    action (step .playing .sentStop) close = .inspect := by rfl

theorem local_choice_survives_stop :
    action (run .playing [.sentStop, .keepLocal]) true = .correct := by rfl

theorem every_correction_is_verified :
    action (step .correcting .sentStop) true = .inspect := by rfl

/- The order you follow and tonight's shuffled queue are independent.
An ordinary viewing follows the explicit selection, even across seasons.
Marking a title watched outside playback only advances the current one. Neither a preview nor a random pick is an explicit choice. -/
inductive Continue where
  | keep | follow | advance
deriving Repr, DecidableEq

def settle (shuffle current finished chose : Bool) : Continue :=
  if shuffle then .keep
  else if (current || chose) && finished then .advance
  else if chose then .follow
  else .keep

def offer (playable inside partialWatch reserved : Bool) : Bool :=
  playable && inside && !partialWatch && !reserved

theorem within_scope (playable inside partialWatch reserved : Bool) :
    offer playable inside partialWatch reserved = true ↔
      playable ∧ inside ∧ ¬partialWatch ∧ ¬reserved := by
  cases playable <;> cases inside <;> cases partialWatch <;> cases reserved <;> decide

theorem next_is_safe (playable inside partialWatch : Bool) :
    offer playable inside partialWatch true = false := by simp [offer]

theorem progress_is_safe (playable inside reserved : Bool) :
    offer playable inside true reserved = false := by simp [offer]

theorem advances_exactly (s c f x : Bool) :
    settle s c f x = .advance ↔ ¬s ∧ (c ∨ x) ∧ f := by
  cases s <;> cases c <;> cases f <;> cases x <;> decide

def applyEpisode (current playing later : Nat) (shuffle finished chose : Bool) : Nat :=
  match settle shuffle (current == playing) finished chose with
  | .keep => current
  | .advance => later
  | .follow => playing

def randomRun (current : Nat) (actions : List (Nat × Nat × Bool)) : Nat :=
  actions.foldl (fun saved (playing, later, ended) =>
    applyEpisode saved playing later true ended false) current

theorem any_shuffle_preserves_order (current : Nat) (actions : List (Nat × Nat × Bool)) :
    randomRun current actions = current := by
  induction actions with
  | nil => rfl
  | cons a rest ih => exact ih

theorem explicit_play (current playing later : Nat) (finished : Bool) :
    applyEpisode current playing later false finished true = if finished then later else playing := by
  cases finished <;> simp [applyEpisode,settle]

theorem marking_another_item_watched_preserves_order (current playing later : Nat) (h : current ≠ playing)
    (finished : Bool) : applyEpisode current playing later false finished false = current := by
  simp [applyEpisode,settle,h]

theorem episode_keys (a b c d : Bool) :
    fromIndex settle (key a b c d) = settle a b c d ∧
    fromIndex offer (key a b c d) = offer a b c d := by
  cases a <;> cases b <;> cases c <;> cases d <;> decide

/- The server can normalize a successfully saved time to zero. A matching
receipt lets us keep that exact frame while paused. A different viewing
supersedes the receipt. Only an unsaved disagreement needs a choice. -/
inductive Resume where
  | remote | localFrame | ask
deriving Repr, DecidableEq

def resumeAt (saved sameReceipt equalTime baseline : Bool) : Resume :=
  if saved then (if sameReceipt then .localFrame else .remote)
  else if equalTime || baseline then .localFrame
  else .ask

theorem no_false_choice (saved sameReceipt equalTime baseline : Bool) :
    resumeAt saved sameReceipt equalTime baseline = .ask ↔
      ¬saved ∧ ¬equalTime ∧ ¬baseline := by
  cases saved <;> cases sameReceipt <;> cases equalTime <;> cases baseline <;> decide

theorem saved_newer_wins (sameTime baseline : Bool) :
    resumeAt true false sameTime baseline = .remote := by rfl

theorem normalized_keeps_frame (equalTime baseline : Bool) :
    resumeAt true true equalTime baseline = .localFrame := by rfl

theorem resume_keys (a b c d : Bool) :
    fromIndex resumeAt (key a b c d) = resumeAt a b c d := by
  cases a <;> cases b <;> cases c <;> cases d <;> decide

def phases : List Phase := [.ready, .playing, .checking, .correcting, .finished, .revoked]
def events : List Event := [.began, .sentStop, .noReceipt, .keepLocal, .verified, .revoke]
def acts : List Action := [.start, .progress, .stop, .inspect, .correct, .ignore]

theorem complete_phases (p : Phase) : p ∈ phases ∧ phases.Nodup := by cases p <;> decide
theorem complete_events (e : Event) : e ∈ events ∧ events.Nodup := by cases e <;> decide

def swiftName [Repr α] (p : α) : String := ((reprStr p).splitOn ".").getLast!

def emitMachine : IO Unit := do
  IO.println ("    enum Phase: Int, CaseIterable, Sendable { case " ++ String.intercalate ", " (phases.map swiftName) ++ " }")
  IO.println ("    enum Event: Int, CaseIterable, Sendable { case " ++ String.intercalate ", " (events.map swiftName) ++ " }")
  IO.println ("    enum Action: Sendable { case " ++ String.intercalate ", " (acts.map swiftName) ++ " }")
  IO.println "    private static let transitions: [[Phase]] = ["
  for p in phases do
    IO.println ("        [" ++ String.intercalate ", " (events.map (fun e => "." ++ swiftName (step p e))) ++ "],")
  IO.println "    ]"
  IO.println "    private static let actions: [[Action]] = ["
  for p in phases do
    IO.println ("        [." ++ swiftName (action p false) ++ ", ." ++ swiftName (action p true) ++ "],")
  IO.println "    ]"
  IO.println "    static func step(_ phase: Phase, _ event: Event) -> Phase {"
  IO.println "        transitions[phase.rawValue][event.rawValue]"
  IO.println "    }"
  IO.println "    static func action(_ phase: Phase, closing: Bool) -> Action {"
  IO.println "        actions[phase.rawValue][closing ? 1 : 0]"
  IO.println "    }"
  IO.println ""

def main (args : List String) : IO Unit := do
  let keys := List.range 16
  if args == ["--examples"] then
    for p in phases do
      for e in events do
        IO.println s!"step {swiftName p} {swiftName e} {swiftName (step p e)}"
      for b in [false, true] do
        IO.println s!"action {swiftName p} {b} {swiftName (action p b)}"
    for v in [false, true] do
      for s in [false, true] do
        for r in [false, true] do
          for u in [false, true] do
            IO.println s!"{v} {s} {r} {u} {reportName (report v s r u)} {inScene v s r u} {swiftName (settle v s r u)} {offer v s r u} {swiftName (resumeAt v s r u)} {canSkip (if v then (if r then 7 else 8) else -1) (if u then 8 else 7) (if s then 9 else 7) 7} {startAllowed v s r u} {staticRoute v s r u} {allowCopy v s r u}"
    return
  let points := keys.map (fun k => "." ++ reportName (fromIndex report k))
  let routes := keys.map (fun k => toString (fromIndex staticRoute k))
  let cast := keys.map (fun k => toString (fromIndex inWindow k))
  IO.println "// Generated by Proof/Decisions.lean. Run Proof/check --write after changing a rule."
  IO.println "enum Decisions {"
  emitMachine
  let resumes := keys.map (fun k => "." ++ swiftName (fromIndex resumeAt k))
  IO.println "    enum Resume { case remote, localFrame, ask }"
  IO.println ("    private static let times: [Resume] = [" ++ String.intercalate ", " resumes ++ "]")
  IO.println "    static func resume(saved: Bool, sameReceipt: Bool, equalTime: Bool, baseline: Bool) -> Resume {"
  IO.println "        times[key(saved, sameReceipt, equalTime, baseline)]"
  IO.println "    }"
  IO.println ""
  let rules := keys.map (fun k => "." ++ swiftName (fromIndex settle k))
  let options := keys.map (fun k => toString (fromIndex offer k))
  IO.println "    enum EpisodeStep { case keep, follow, advance }"
  IO.println ("    private static let order: [EpisodeStep] = [" ++ String.intercalate ", " rules ++ "]")
  IO.println ("    private static let offers = [" ++ String.intercalate ", " options ++ "]")
  IO.println "    static func episode(shuffle: Bool, current: Bool, finished: Bool, chose: Bool) -> EpisodeStep {"
  IO.println "        order[key(shuffle, current, finished, chose)]"
  IO.println "    }"
  IO.println "    static func canShuffle(playable: Bool, inside: Bool, started: Bool, reserved: Bool) -> Bool {"
  IO.println "        offers[key(playable, inside, started, reserved)]"
  IO.println "    }"
  IO.println ""
  IO.println "    enum Report { case stopAndSignIn, waitForPicture, retry, ask, send }"
  IO.println "    private static let reports: [Report] = ["
  for row in [0:4] do IO.println ("        " ++ String.intercalate ", " ((points.drop (4 * row)).take 4) ++ ",")
  IO.println "    ]"
  IO.println ("    private static let routes = [" ++ String.intercalate ", " routes ++ "]")
  IO.println ("    private static let windows = [" ++ String.intercalate ", " cast ++ "]")
  IO.println ""
  IO.println "    private static func key(_ a: Bool, _ b: Bool, _ c: Bool, _ d: Bool) -> Int {"
  IO.println "        (a ? 8 : 0) + (b ? 4 : 0) + (c ? 2 : 0) + (d ? 1 : 0)"
  IO.println "    }"
  IO.println ""
  let copies := keys.map (fun k => toString (fromIndex allowCopy k))
  IO.println ("    private static let copies = [" ++ String.intercalate ", " copies ++ "]")
  IO.println "    static func allowCopy(enabled: Bool, playback: Bool, download: Bool, unrestricted: Bool) -> Bool {"
  IO.println "        copies[key(enabled, playback, download, unrestricted)]"
  IO.println "    }"
  IO.println ""
  IO.println "    static func staticRoute(http: Bool, file: Bool, remote: Bool, dynamic: Bool) -> Bool {"
  IO.println "        routes[key(http, file, remote, dynamic)]"
  IO.println "    }"
  IO.println ""
  IO.println "    static func report(viewer: Bool, settled: Bool, reachable: Bool, unchanged: Bool) -> Report {"
  IO.println "        reports[key(viewer, settled, reachable, unchanged)]"
  IO.println "    }"
  IO.println ""
  IO.println "    static func canStartOnTV(permission: Bool, viewer: Bool, idle: Bool, edition: Bool) -> Bool {"
  IO.println "        windows[key(permission, viewer, idle, edition)]"
  IO.println "    }"
  IO.println ""
  IO.println "    static func canSkip(start: Int64, end: Int64, duration: Int64, time: Int64) -> Bool {"
  IO.println "        windows[key(0 <= start, end < duration, start <= time, time < end)]"
  IO.println "    }"
  IO.println ""
  IO.println "    static func inScene(edition: Bool, credit: Bool, start: Int64, end: Int64, time: Int64) -> Bool {"
  IO.println "        windows[key(edition, credit, start <= time, time < end)]"
  IO.println "    }"
  IO.println "}"
