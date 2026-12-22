-- SPDX-FileCopyrightText: 2026 tao3k team and Contributors
-- SPDX-License-Identifier: Apache-2.0 AND LGPL-2.1-or-later
import YuanxuProof.ModuleSystem.Graph.PublicationReads

namespace YuanxuProof.ModuleSystem.Graph.PublicationWitness
open PublicationReads TestAdmission
open Loading.IncrementalRoles

variable {Read Owner Failure Result : Type}

/-- A native witness may cover the signed edges of a read only if the writer
reports every freshness change. This turns the existing reverse registration
into an eligibility proof for the *current* checkpoint, without allowing a
failed witness, unknown route, or untracked write to skip the original replay. -/
theorem covered_read_is_current
    (deps : Read → List Read) (roots : Owner → List Read)
    (receiver : Read → Owner) (registered : Owner → Owner → Prop)
    (changed : Owner → Prop) (owner : Owner)
    (initial actual : Read → Except Failure Unit)
    (registration : TrackedEdit.Covers deps roots receiver registered)
    (writeFrame : ∀ read, ¬ changed (receiver read) → initial read = actual read)
    (current : Current deps (roots owner) (fun read => initial read = .ok ()))
    (unaffected : ¬ Affected registered changed owner)
    (read : Read) (member : Demanded deps (roots owner) read) :
    actual read = .ok () := by
  apply TrackedEdit.retain_current_after_tracked_edit deps roots receiver registered changed
    (fun read => initial read = .ok ()) (fun read => actual read = .ok ()) owner
    registration (fun read stable accepted => (writeFrame read stable) ▸ accepted)
    current unaffected read member

/-- Protecting the registered witness blocks a native edit to any covered
receiver, provided the native edit preflights the whole invalidation closure. -/
theorem covered_edit_reaches_protected_witness
    (deps : Read → List Read) (roots : Owner → List Read)
    (receiver : Read → Owner) (registered : Owner → Owner → Prop)
    (changed : Owner → Prop) (owner : Owner)
    (registration : TrackedEdit.Covers deps roots receiver registered)
    (read : Read) (demanded : Demanded deps (roots owner) read)
    (edit : changed (receiver read)) :
    Affected registered changed owner :=
  .consumer (registration owner read demanded) (.source edit)

/-- Revision and route probes decide eligibility before the first ordered read.
No authorization or refusal is reported by the probe itself. -/
def checkpoint (covered : Bool) (order uncovered : List Read)
    (authenticate : Read → Except Failure Unit) :
    Except Failure Unit :=
  authenticateAndVisit authenticate (fun _ => ())
    (if covered then uncovered else order)

theorem checkpoint_preserves_first_refusal
    (covered : Bool) (keep : Read → Bool)
    (authenticate : Read → Except Failure Unit) (order uncovered : List Read)
    (projection : uncovered = order.filter keep)
    (sound : covered = true → PrefixCovered authenticate keep order) :
    checkpoint covered order uncovered authenticate =
      authenticateAndVisit authenticate (fun _ => ()) order := by
  subst uncovered
  cases status : covered with
  | false => simp [checkpoint]
  | true => simpa [checkpoint] using
      prefix_guarded_reads_preserve_first_refusal authenticate keep order (sound status)

/-- Gerbil expansion and author code each end the observation interval.
Eligibility, including the native witness and the installed route, is sampled
again after each effect. Their actual ordered reads still run as before. -/
def aroundEffect (before : Except Failure Unit) (action : Except Failure Result)
    (after : Result → Except Failure Unit) : Except Failure Result := do
  before
  let value ← action
  after value
  pure value

theorem independent_effect_preserves_result
    (beforeEligible : Bool) (afterEligible : Result → Bool)
    (keep : Read → Bool) (order uncovered : List Read)
    (before : Read → Except Failure Unit) (after : Result → Read → Except Failure Unit)
    (action : Except Failure Result)
    (projection : uncovered = order.filter keep)
    (beforeSound : beforeEligible = true → PrefixCovered before keep order)
    (afterSound : ∀ result, afterEligible result = true → PrefixCovered (after result) keep order) :
    aroundEffect (checkpoint beforeEligible order uncovered before) action
      (fun result => checkpoint (afterEligible result) order uncovered (after result)) =
    aroundEffect (authenticateAndVisit before (fun _ => ()) order) action
      (fun result => authenticateAndVisit (after result) (fun _ => ()) order) := by
  simp only [checkpoint_preserves_first_refusal _ _ _ _ _ projection beforeSound,
    checkpoint_preserves_first_refusal _ _ _ _ _ projection (afterSound _)]

/-- If two runtime states have the same witness and route observations but
different original replay results, those observations cannot replace replay.
An unchanged witness after a lazy fill or a direct store write gives this cut. -/
theorem checkpoint_must_distinguish_replay {State Observation : Type}
    (probe : State → Observation) (replay : State → Except Failure Unit)
    (before after : State) (sameProbe : probe before = probe after)
    (changedReplay : replay before ≠ replay after) :
    ¬ ∃ accept : Observation → Except Failure Unit,
      ∀ state, accept (probe state) = replay state := by
  rintro ⟨accept, exactReplay⟩
  exact changedReplay ((exactReplay before).symm.trans
    ((congrArg accept sameProbe).trans (exactReplay after)))

-- A changed route, signed payload, or receiver falls back before a later
-- retained read can change which refusal is reported.
example :
    checkpoint false [0, 1] [1] (fun read : Nat => .error read) = .error 0 := rfl

-- A successful entry probe does not certify the return probe.
example :
    aroundEffect (checkpoint true [0] [] (fun _ : Nat => .ok ()))
      (.ok true)
      (fun result => checkpoint (!result) [0] [] (fun read : Nat => .error read))
      = .error 0 := rfl

-- A raw slot-store update could preserve the owner revision while making
-- the original read stale. Such a route cannot contribute to coverage.
example :
    checkpoint true [0] [] (fun read : Nat => .error read) ≠
      checkpoint false [0] [] (fun read : Nat => .error read) := by
  intro equal
  cases equal

inductive ReadKind where
  | storedSlot | cacheMiss | bootstrap | structural
  deriving DecidableEq

/-- Facts established for the current observation interval. Route identity
does not establish either signed-record integrity or write coverage. -/
structure ReadInterval where
  owned : Bool
  issuerFixed : Bool
  routeFixed : Bool
  slotWritesTracked : Bool

def coveredIn (interval : ReadInterval) (kind : ReadKind) : Bool :=
  decide (kind = .storedSlot) && interval.owned && interval.issuerFixed &&
    interval.routeFixed && interval.slotWritesTracked

theorem covered_in_requires_owned_stored_slot
    (interval : ReadInterval) (kind : ReadKind) :
    coveredIn interval kind = true ↔
      kind = .storedSlot ∧ interval.owned = true ∧ interval.issuerFixed = true ∧
        interval.routeFixed = true ∧ interval.slotWritesTracked = true := by
  simp [coveredIn, Bool.and_eq_true, and_assoc]

theorem a_live_miss_stays_in_replay (interval : ReadInterval) :
    coveredIn interval .cacheMiss = false := rfl

theorem opaque_effect_requires_new_qualification (interval : ReadInterval) (kind : ReadKind) :
    coveredIn { interval with owned := false } kind = false := by
  simp [coveredIn]

-- Matching issuer and route still leave an untracked store write uncovered.
example : coveredIn ⟨true, true, true, false⟩ .storedSlot = false := rfl

/-- Connect the classification to the ordered replay. The native writer
frame is required only for covered records. The complete index still has to
reach every receiver of those records, including signed descendants. -/
theorem covered_partition_preserves_first_refusal
    (deps : Read → List Read) (roots : Owner → List Read)
    (receiver : Read → Owner) (registered : Owner → Owner → Prop)
    (changed : Owner → Prop) (owner : Owner) (order : List Read)
    (interval : ReadInterval) (kind : Read → ReadKind)
    (initial actual : Read → Except Failure Unit)
    (complete : TrackedEdit.Covers deps roots receiver registered)
    (ordered : ∀ read ∈ order, Demanded deps (roots owner) read)
    (current : Current deps (roots owner) (fun read => initial read = .ok ()))
    (unaffected : ¬ Affected registered changed owner)
    (writeFrame : ∀ read, coveredIn interval (kind read) = true →
      ¬ changed (receiver read) → initial read = actual read) :
    authenticateAndVisit actual (fun _ => ())
      (order.filter (fun read => !coveredIn interval (kind read))) =
      authenticateAndVisit actual (fun _ => ()) order := by
  apply prefix_guarded_reads_preserve_first_refusal
  intro earlier read later shape omitted _
  have covered : coveredIn interval (kind read) = true := by simpa using omitted
  have member := ordered read (by simp [shape])
  have unchanged := TrackedEdit.clean_owner_has_no_changed_read deps roots receiver registered
    changed owner complete unaffected read member
  rw [← writeFrame read covered unchanged]
  exact current read member

section Registration

variable {Projection State Witness : Type}

/-- The observations used by the first native checkpoint's return and by
registration entry. "Slot" includes the live receiver revision, store and
selected record/value, including a miss becoming present without a write. -/
structure ReadObservation (Failure : Type) where
  issued : Except Failure Unit
  key : Except Failure Unit
  route : Except Failure Unit
  slot : Except Failure Unit

def ReadObservation.live (view : ReadObservation Failure) : Except Failure Unit := do
  view.key
  view.route
  view.slot

def returnedReads (observe : Read → ReadObservation Failure) (order : List Read) :
    Except Failure Unit :=
  authenticateAndVisit (fun read => do
    (observe read).issued
    (observe read).live) (fun _ => ()) order

def registrationEntryReads (observe : Read → ReadObservation Failure) (order : List Read) :
    Except Failure Unit :=
  splitReplayEntry (fun read => (observe read).issued) (fun read => (observe read).live) order

theorem returned_reads_preserved_on_exact_support
    (returned entry : Read → ReadObservation Failure) (order : List Read)
    (same : ∀ read ∈ order, returned read = entry read) :
    returnedReads returned order = returnedReads entry order := by
  induction order with
  | nil => rfl
  | cons read tail ih =>
    have first := same read (by simp)
    have rest := ih (fun read member => same read (by simp [member]))
    simp only [returnedReads, authenticateAndVisit] at rest ⊢
    rw [first, rest]

/-- Successful serial return checks imply the registration entry's split
issuance and live passes only under the same observed read state. An exact
signed projection accounts for the original root spine and its preorder. -/
theorem successful_return_covers_registration_entry
    (returned entry : Read → ReadObservation Failure) (order : List Read)
    (same : ∀ read ∈ order, returned read = entry read)
    (passed : returnedReads returned order = .ok ()) :
    registrationEntryReads entry order = .ok () := by
  have stillReturned := (returned_reads_preserved_on_exact_support returned entry order same).symm.trans passed
  exact fused_entry_success_covers_both_checks
    (fun read => (entry read).issued) (fun read => (entry read).live) order stillReturned

/-- Histories compose across each intervening operation only when it preserves
all issued, key, route and live-slot observations on the actual support. -/
theorem handoff_preserves_observations
    (order : List Read) (returned intermediate entry : Read → ReadObservation Failure)
    (first : ∀ read ∈ order, returned read = intermediate read)
    (second : ∀ read ∈ order, intermediate read = entry read) :
    ∀ read ∈ order, returned read = entry read :=
  fun read member => (first read member).trans (second read member)

-- Same root, issuer, route and key, with a distinct slot observation after
-- a peer write, a raw store update, or a lazy fill. Order and returned
-- success give no approval for the later independent entry.
example :
    let clean : ReadObservation String := ⟨.ok (), .ok (), .ok (), .ok ()⟩
    let stale : ReadObservation String := { clean with slot := .error "stale slot dependency" }
    returnedReads (fun _ : Unit => clean) [()] = .ok () ∧
      registrationEntryReads (fun _ : Unit => stale) [()] = .error "stale slot dependency" := by
  exact ⟨rfl, rfl⟩

-- Rechecking one changed interval must still reject bad issuance before a
-- stale value. The serial return and split entry have different priorities.
example :
    let observe : Bool → ReadObservation String := fun last =>
      if last then ⟨.error "unissued slot dependency", .ok (), .ok (), .ok ()⟩
      else ⟨.ok (), .ok (), .ok (), .error "stale slot dependency"⟩
    returnedReads observe [false, true] = .error "stale slot dependency" ∧
      registrationEntryReads observe [false, true] = .error "unissued slot dependency" := by
  exact ⟨rfl, rfl⟩

/-- The original entry, effect and return remain distinct. The projection
contains identities and ordered positions, never a successful verdict. -/
def guardedCheckpoint
    (project : Except Failure Projection)
    (entry : Projection → Except Failure Unit)
    (effect : Except Failure (Result × State))
    (returned : Projection → State → Except Failure Unit) :
    Except Failure (Projection × Result × State) := do
  let plan ← project
  entry plan
  let (value, state) ← effect
  returned plan state
  pure (plan, value, state)

def registerChecked
    (plan : Projection) (value : Result) (state : State)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit) :
    Except Failure (Result × Witness) := do
  let (pending, next) ← register plan state
  verify plan next
  pure (value, pending)

theorem effect_return_refusal_precedes_registration
    (plan : Projection) (value : Result) (state : State)
    (entry : Projection → Except Failure Unit)
    (returned : Projection → State → Except Failure Unit)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit) (failure : Failure)
    (entered : entry plan = .ok ())
    (refused : returned plan state = .error failure) :
    (do
      let (ready, result, next) ← guardedCheckpoint (.ok plan) entry (.ok (value, state)) returned
      registerChecked ready result next register verify) = .error failure := by
  simp [guardedCheckpoint, entered, refused, Except.bind, bind]

/-- A reusable issued projection removes reconstruction only. Live entry
and return still run, even when registration starts in a new interval. -/
theorem registration_reuses_topology_with_live_entry
    (state : State) (value : Result) (plan : Projection)
    (rebuild : State → Except Failure Projection)
    (entry : Projection → State → Except Failure Unit)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit)
    (sameProjection : rebuild state = .ok plan) :
    (do
      let rebuilt ← rebuild state
      entry rebuilt state
      registerChecked rebuilt value state register verify) =
    (do
      entry plan state
      registerChecked plan value state register verify) := by
  simp [sameProjection, Except.bind, bind]

/-- With the exact original root spine and authenticated edges, the return
checkpoint can supply the already built projection to native registration.
The final check after writing reverse edges is independent. Failure at
any stage leaves the pending witness unpublished. -/
theorem registration_reuses_validated_projection
    (prior : Except Failure (Projection × Result × State))
    (rebuild : State → Except Failure Projection)
    (registrationEntry : Projection → State → Except Failure Unit)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit)
    (sameProjection : ∀ plan value state, prior = .ok (plan, value, state) →
      rebuild state = .ok plan)
    (sameCut : ∀ plan value state, prior = .ok (plan, value, state) →
      registrationEntry plan state = .ok ()) :
    (do
      let (_, value, state) ← prior
      let plan ← rebuild state
      registrationEntry plan state
      registerChecked plan value state register verify) =
    (do
      let (plan, value, state) ← prior
      registerChecked plan value state register verify) := by
  cases result : prior with
  | error failure => rfl
  | ok payload =>
    obtain ⟨plan, value, state⟩ := payload
    simp [Except.bind, bind, sameProjection plan value state result, sameCut plan value state result]

/-- Discharge the abstract same-cut hypothesis from the runtime observations
on every read of the exact signed projection. The registration return check
still runs on the state after writing the reverse edges. -/
theorem registration_fuses_after_observation_preserving_handoff
    (prior : Except Failure (Projection × Result × State))
    (order : Projection → List Read)
    (rebuild : State → Except Failure Projection)
    (returnObservation entryObservation : State → Read → ReadObservation Failure)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit)
    (sameProjection : ∀ plan value state, prior = .ok (plan, value, state) →
      rebuild state = .ok plan)
    (returnPassed : ∀ plan value state, prior = .ok (plan, value, state) →
      returnedReads (returnObservation state) (order plan) = .ok ())
    (preserved : ∀ plan value state, prior = .ok (plan, value, state) →
      ∀ read ∈ order plan, returnObservation state read = entryObservation state read) :
    (do
      let (_, value, state) ← prior
      let plan ← rebuild state
      registrationEntryReads (entryObservation state) (order plan)
      registerChecked plan value state register verify) =
    (do
      let (plan, value, state) ← prior
      registerChecked plan value state register verify) := by
  refine registration_reuses_validated_projection prior rebuild
    (fun plan state => registrationEntryReads (entryObservation state) (order plan))
    register verify sameProjection ?_
  intro plan value state accepted
  exact successful_return_covers_registration_entry _ _ _
    (preserved plan value state accepted) (returnPassed plan value state accepted)

theorem post_registration_refusal_keeps_witness_private
    (plan : Projection) (value : Result) (state next : State) (pending : Witness)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit) (failure : Failure)
    (enrolled : register plan state = .ok (pending, next))
    (refused : verify plan next = .error failure) :
    registerChecked plan value state register verify = .error failure := by
  simp [registerChecked, enrolled, refused, Except.bind, bind]

-- The wall cost is not modeled. One projection and one redundant
-- registration-entry sweep disappear. Native edge writes and the last
-- verification still run.
example (project enter action returned writes verify : Nat) :
    project + enter + action + returned + writes + verify + (project + enter) =
      (project + enter + action + returned) + (project + enter + writes + verify) := by
  ac_rfl

end Registration

namespace ApprovalBoundary

inductive Writer where
  | coordinated (domain : Nat)
  | ordinaryEdit
  | lazyFill
  | directStore
  deriving DecidableEq

/-- A publishing thread holds the approval-domain mutex. A peer write through
revise-approval! must acquire that exact mutex. Ordinary edits and slot-store
operations do not acquire it. Deferred events can run after the boundary. -/
def deferred (held : Nat) : Writer → Bool
  | .coordinated domain => held == domain
  | _ => false

def within (held : Nat) (applyWrite : Writer → State → State)
    (state : State) (writers : List Writer) : State :=
  (writers.filter (fun writer => !deferred held writer)).foldl
    (fun state writer => applyWrite writer state) state

theorem only_writers_in_the_held_domain_are_deferred (held : Nat) (writer : Writer) :
    deferred held writer = true ↔ writer = .coordinated held := by
  cases writer with
  | coordinated domain =>
    change (held == domain) = true ↔ Writer.coordinated domain = Writer.coordinated held
    rw [beq_iff_eq, Writer.coordinated.injEq]
    exact eq_comm
  | ordinaryEdit => simp [deferred]
  | lazyFill => simp [deferred]
  | directStore => simp [deferred]

theorem publication_boundary_preserves_read_support
    (held : Nat) (applyWrite : Writer → State → State)
    (observe : State → Read → ReadObservation Failure)
    (order : List Read) (writers : List Writer) (state : State)
    (unblocked : ∀ writer ∈ writers, deferred held writer = false →
      ∀ current read, read ∈ order → observe (applyWrite writer current) read = observe current read) :
    ∀ read ∈ order, observe (within held applyWrite state writers) read = observe state read := by
  induction writers generalizing state with
  | nil => simp [within]
  | cons writer rest ih =>
    have tail : ∀ w ∈ rest, deferred held w = false →
        ∀ current read, read ∈ order → observe (applyWrite w current) read = observe current read :=
      fun w member => unblocked w (List.mem_cons_of_mem _ member)
    intro read member
    cases blocked : deferred held writer with
    | true =>
      simpa [within, blocked] using ih state tail read member
    | false =>
      have remaining := ih (applyWrite writer state) tail read member
      have step := unblocked writer (by simp) blocked state read member
      simpa [within, blocked] using remaining.trans step

/-- The lock can discharge the handoff obligation for coordinated peers.
Every unblocked writer must separately preserve the exact selected reads.
Any path without that proof needs the original split registration entry. -/
theorem approval_boundary_covers_registration_entry
    (held : Nat) (applyWrite : Writer → State → State)
    (observe : State → Read → ReadObservation Failure)
    (order : List Read) (writers : List Writer) (state : State)
    (returned : returnedReads (observe state) order = .ok ())
    (unblocked : ∀ writer ∈ writers, deferred held writer = false →
      ∀ current read, read ∈ order → observe (applyWrite writer current) read = observe current read) :
    registrationEntryReads (observe (within held applyWrite state writers)) order = .ok () := by
  apply successful_return_covers_registration_entry (observe state) _ order _ returned
  intro read member
  exact (publication_boundary_preserves_read_support held applyWrite observe order
    writers state unblocked read member).symm

private def observedSlot (stale : Bool) : ReadObservation String :=
  ⟨.ok (), .ok (), .ok (), if stale then .error "stale slot dependency" else .ok ()⟩

/-- Even with the mutex held, each uncoordinated route can change a live
slot observation. This also covers a policy writer in another domain. -/
theorem uncoordinated_change_can_refuse_registration
    (held : Nat) (writer : Writer) (unblocked : deferred held writer = false) :
    returnedReads (fun _ : Unit => observedSlot false) [()] = .ok () ∧
      registrationEntryReads
        (fun _ : Unit => observedSlot (within held (fun _ _ => true) false [writer])) [()]
        = .error "stale slot dependency" := by
  simp [within, unblocked, returnedReads, registrationEntryReads, observedSlot,
    splitReplayEntry, authenticateAndVisit, ReadObservation.live, Except.bind, bind]

example :
    within 0 (fun (_ : Writer) (_ : Bool) => true) false [.coordinated 0] = false := rfl

end ApprovalBoundary

namespace MixedRegistration

open ApprovalBoundary
variable {State : Type}

/-- Keep issuance over the complete signed projection. Only the live pass
may omit records proved current by the held domain and its write frame.
Filtering the already authenticated preorder preserves unknown descendants
of covered records. The original root spine and signed edges stay intact. -/
def entry (qualified : Bool) (covered : Read → Bool)
    (observe : Read → ReadObservation Failure) (order : List Read) :
    Except Failure Unit := do
  authenticateAndVisit (fun read => (observe read).issued) (fun _ => ()) order
  let liveOrder := if qualified then order.filter (fun read => !covered read) else order
  authenticateAndVisit (fun read => (observe read).live) (fun _ => ()) liveOrder

theorem lost_domain_uses_complete_entry (covered : Read → Bool)
    (observe : Read → ReadObservation Failure) (order : List Read) :
    entry false covered observe order = registrationEntryReads observe order := rfl

theorem empty_coverage_uses_complete_entry (covered : Read → Bool)
    (observe : Read → ReadObservation Failure) (order : List Read)
    (none : ∀ read ∈ order, covered read = false) :
    entry true covered observe order = registrationEntryReads observe order := by
  have retained : order.filter (fun read => !covered read) = order := by
    induction order with
    | nil => rfl
    | cons read rest ih =>
      have tail := ih (fun next member => none next (by simp [member]))
      simp [none read (by simp), tail]
  simp [entry, registrationEntryReads, splitReplayEntry, retained]

private theorem successful_scan_covers_member (check : Read → Except Failure Unit)
    (order : List Read) (read : Read) (member : read ∈ order)
    (passed : authenticateAndVisit check (fun _ => ()) order = .ok ()) :
    check read = .ok () := by
  induction order with
  | nil => cases member
  | cons first rest ih =>
    cases result : check first with
    | error cause => simp [authenticateAndVisit, result, Except.bind, bind] at passed
    | ok accepted =>
      cases accepted
      rcases List.mem_cons.mp member with equal | tail
      · simpa [equal] using result
      · exact ih tail (by simpa [authenticateAndVisit, result, Except.bind, bind] using passed)

theorem preserves_first_refusal
    (qualified : Bool) (covered : Read → Bool)
    (observe : Read → ReadObservation Failure) (order : List Read)
    (current : qualified = true → ∀ read ∈ order, covered read = true → (observe read).live = .ok ()) :
    entry qualified covered observe order = registrationEntryReads observe order := by
  cases accepted : qualified with
  | false => rfl
  | true =>
    unfold entry registrationEntryReads splitReplayEntry
    have same : authenticateAndVisit (fun read => (observe read).live) (fun _ => ())
        (order.filter (fun read => !covered read)) =
          authenticateAndVisit (fun read => (observe read).live) (fun _ => ()) order := by
      apply prefix_guarded_reads_preserve_first_refusal
      intro prior read rest shape omitted _
      exact current accepted read (by simp [shape]) (by simpa using omitted)
    simp only [ite_true, same]

/-- Use the domain frame on precisely the covered part of the selected
preorder. Concurrent effects may invalidate any residual record. The
entry still authenticates all issued records ahead of the live pass. -/
theorem domain_partition_preserves_first_refusal
    (held : Nat) (applyWrite : Writer → State → State)
    (observe : State → Read → ReadObservation Failure) (order : List Read)
    (covered : Read → Bool) (writers : List Writer) (state : State)
    (returned : returnedReads (observe state) order = .ok ())
    (unblocked : ∀ writer ∈ writers, deferred held writer = false →
      ∀ current read, read ∈ order → covered read = true →
        observe (applyWrite writer current) read = observe current read) :
    entry true covered (observe (within held applyWrite state writers)) order =
      registrationEntryReads (observe (within held applyWrite state writers)) order := by
  apply preserves_first_refusal
  intro _ read member coveredRead
  have initial := successful_return_covers_registration_entry (observe state) (observe state)
    order (fun _ _ => rfl) returned
  have live : (observe state read).live = .ok () := by
    unfold registrationEntryReads splitReplayEntry at initial
    cases issued : authenticateAndVisit (fun r => (observe state r).issued) (fun _ => ()) order with
    | error cause => simp [issued, Except.bind, bind] at initial
    | ok result =>
      cases result
      exact successful_scan_covers_member _ order read member
        (by simpa [issued, Except.bind, bind] using initial)
  have coveredMember : read ∈ order.filter covered := List.mem_filter.mpr ⟨member, coveredRead⟩
  have frame := publication_boundary_preserves_read_support held applyWrite observe
    (order.filter covered) writers state
    (fun writer present allowed current next nextCovered =>
      unblocked writer present allowed current next (List.mem_filter.mp nextCovered).1
        (List.mem_filter.mp nextCovered).2)
    read coveredMember
  rw [frame]
  exact live

/-- Only the entry changes. The original expansion or callback and its
independently sampled return (including its own refusal order) still run. -/
theorem independent_effect_keeps_original_return
    (qualified : Bool) (covered : Read → Bool)
    (before : Read → ReadObservation Failure) (order : List Read)
    (effect : Except Failure Result) (after : Result → Read → ReadObservation Failure)
    (current : qualified = true → ∀ read ∈ order, covered read = true → (before read).live = .ok ()) :
    aroundEffect (entry qualified covered before order) effect
      (fun result => returnedReads (after result) order) =
    aroundEffect (registrationEntryReads before order) effect
      (fun result => returnedReads (after result) order) := by
  rw [preserves_first_refusal qualified covered before order current]

-- A stale residual is still refused when another record is covered.
example :
    let read : Bool → ReadObservation String := fun controlled =>
      ⟨.ok (), .ok (), .ok (), if controlled then .ok () else .error "stale slot dependency"⟩
    entry true id read [true, false] = .error "stale slot dependency" := rfl

-- A stale residual cannot outrank a later issuance refusal. Even a record
-- that was eligible to skip the live pass is still authenticated up front.
example :
    let read : Bool → ReadObservation String := fun controlled =>
      if controlled then ⟨.error "unissued slot dependency", .ok (), .ok (), .ok ()⟩
      else ⟨.ok (), .ok (), .ok (), .error "stale slot dependency"⟩
    entry true id read [false, true] = .error "unissued slot dependency" := rfl

theorem unblocked_residual_change_still_refuses
    (held : Nat) (writer : Writer) (unblocked : deferred held writer = false) :
    let observe := fun changed controlled : Bool =>
      ApprovalBoundary.observedSlot (changed && !controlled)
    returnedReads (observe false) [true, false] = .ok () ∧
      entry true id (observe (within held (fun _ _ => true) false [writer])) [true, false] =
        .error "stale slot dependency" := by
  simp [within, unblocked, returnedReads, entry, ApprovalBoundary.observedSlot,
    authenticateAndVisit, ReadObservation.live, Except.bind, bind]

-- A residual scan starts with fresh routing state. The retained read can
-- become the first occurrence of its receiver once a covered read is removed.
example :
    routeSchedule ([] : List Nat) [some 0, some 0] = [true, false] ∧
      routeSchedule ([] : List Nat) [some 0] = [true] := ⟨rfl, rfl⟩

end MixedRegistration

namespace ReceiverHandoff

variable {Projection State Witness : Type}

/-- Rechecking the signed child lists on the old demanded support and
matching the root spine preserve first-occurrence receiver positions. This
does not assert liveness of the records, routes, or cells. -/
theorem matching_signed_support_preserves_receiver_ordinals
    {Receiver : Type} [DecidableEq Read] [DecidableEq Receiver]
    (old next : Read → List Read) (roots : List Read) (receiver : Read → Receiver)
    (signed : ∀ read, Demanded old roots read → next read = old read)
    (fuel : Nat) :
    (((discover next fuel ⟨[], roots⟩).seen.reverse.map receiver).eraseDups).zipIdx =
      (((discover old fuel ⟨[], roots⟩).seen.reverse.map receiver).eraseDups).zipIdx := by
  have same := discover_agrees_inside old next (Demanded old roots)
    (fun parent reached child edge => Demanded.dependency parent child reached edge)
    signed fuel ⟨[], roots⟩
    ⟨by simp, fun node member => Demanded.root node member⟩
  rw [same]

/-- Private projection selection from an earlier admission. A false shape
match uses the original selector. Live freshness is checked by the consumer. -/
def select (compatible : Bool) (prepared : Projection)
    (original : Except Failure Projection) : Except Failure Projection :=
  if compatible then .ok prepared else original

/-- The registration entry reauthenticates all issued records before
checking the live routes and slots. The original order and receiver index
are shared as structure, including positions and edge insertion order. -/
def enroll (project : Except Failure Projection) (state : State) (value : Result)
    (order : Projection → List Read) (observe : State → Read → ReadObservation Failure)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit) : Except Failure (Result × Witness) := do
  let plan ← project
  registrationEntryReads (observe state) (order plan)
  registerChecked plan value state register verify

theorem matched_index_preserves_registration
    (compatible : Bool) (prepared : Projection) (original : Except Failure Projection)
    (state : State) (value : Result) (order : Projection → List Read)
    (observe : State → Read → ReadObservation Failure)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit)
    (exactTopology : compatible = true → original = .ok prepared) :
    enroll (select compatible prepared original) state value order observe register verify =
      enroll original state value order observe register verify := by
  cases matched : compatible with
  | false => rfl
  | true => simp [select, exactTopology matched]

/-- The original checkpoint must complete independently. The policy or
callback after that checkpoint can change the roots and live observations.
Select structure against that later state and keep both registration checks. -/
theorem direct_handoff_keeps_effects_and_refusals
    (checkpoint : Except Failure (Projection × Result × State))
    (intervening : State → Except Failure State)
    (compatible : Projection → State → Bool) (original : State → Except Failure Projection)
    (order : Projection → List Read) (observe : State → Read → ReadObservation Failure)
    (register : Projection → State → Except Failure (Witness × State))
    (verify : Projection → State → Except Failure Unit)
    (exactTopology : ∀ plan state, compatible plan state = true → original state = .ok plan) :
    (do
      let (plan, value, firstState) ← checkpoint
      let state ← intervening firstState
      enroll (select (compatible plan state) plan (original state)) state value order observe register verify) =
    (do
      let (_, value, firstState) ← checkpoint
      let state ← intervening firstState
      enroll (original state) state value order observe register verify) := by
  cases outcome : checkpoint with
  | error cause => rfl
  | ok payload =>
    obtain ⟨plan, value, firstState⟩ := payload
    cases effect : intervening firstState with
    | error cause => simp [effect, Except.bind, bind]
    | ok state =>
      simpa [effect, Except.bind, bind] using
        matched_index_preserves_registration (compatible plan state) plan (original state)
          state value order observe register verify (exactTopology plan state)

-- When a later effect replaces the root spine, use the later index even
-- if the previously authenticated index is still held in the native call.
example : select false [1] (.ok [2] : Except String (List Nat)) = .ok [2] := rfl

end ReceiverHandoff

/-- Count live record checks. Initial registration includes the entire trace.
Each successful subsequent guard still checks every uncovered record.
Cuts which lose coverage pay for the original complete check. -/
def liveChecks (records uncovered : Nat) (qualified fallback : Nat) : Nat :=
  records + qualified * uncovered + fallback * records

theorem covered_partition_accounts_for_all_checks
    (covered uncovered qualified fallback : Nat) :
    liveChecks (covered + uncovered) uncovered qualified fallback + qualified * covered =
      (1 + qualified + fallback) * (covered + uncovered) := by
  unfold liveChecks
  simp only [Nat.add_mul, Nat.mul_add, Nat.one_mul]
  ac_rfl

-- Zero eligible reads incur no reduction when registration replaces one
-- original sweep. This model excludes index allocations and wall clock.
example : 10000 * liveChecks 916 916 5 0 = 54960000 := by decide

end YuanxuProof.ModuleSystem.Graph.PublicationWitness
