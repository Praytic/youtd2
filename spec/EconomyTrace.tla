------------------------- MODULE EconomyTrace -------------------------
(***************************************************************************)
(* Trace validation for the YouTD2 economy: scope item 7, second slice.  *)
(* This module ties the Economy design spec to the game through the      *)
(* trace lines the SimBus trace recorder writes to sim_trace.log.        *)
(*                                                                         *)
(* A trace file holds every player's lines interleaved. Economy state    *)
(* is per player except for the shared team lives, and one player's      *)
(* economy actions never change another player's balances, so            *)
(* preprocessing keeps the lines of one player, named before validation  *)
(* as the constant TracePlayer, and this module validates that player's  *)
(* economy on its own. The lives lines and the other players' lines are  *)
(* filtered out; lives gate no economy action in the design spec, so     *)
(* dropping them loses no balance check.                                 *)
(*                                                                         *)
(* Each trace step either consumes one log line by running the Economy   *)
(* action that line records, with assertions on the balances before and  *)
(* after, or it is a silent step for an external gold or tome change     *)
(* that no economy line records (see the deviations below). Validation   *)
(* succeeds when TLC, searching depth-first, finds a behavior that       *)
(* consumes every line and then stutters in the done step. A behavior    *)
(* that stops before the last line deadlocks, and TLC reports that       *)
(* deadlock as the validation failure; there is no counterexample        *)
(* trace to read in that case, the diagnosis is the last line consumed   *)
(* and the state it stopped in.                                          *)
(*                                                                         *)
(* Deviations between the log and the design spec, enumerated in plain   *)
(* words from the code (src/singletons/trace_recorder.gd, sim_bus.gd,    *)
(* src/actions/action.gd and the five economy action files):             *)
(*                                                                         *)
(* The log carries real tower identifiers and real centiunit amounts,    *)
(* while the design spec works with four abstract tower kinds at about   *)
(* a tenth of the game's scale, the same scaling the Economy module      *)
(* header describes. Preprocessing therefore maps each tower identifier  *)
(* to the kind whose cost, food and tome price the tower has in the      *)
(* design spec, and scales every balance in the line the same way. A     *)
(* real tower whose prices have no kind at this scale cannot be          *)
(* validated by this slice, and preprocessing must not invent a kind     *)
(* for it.                                                               *)
(*                                                                         *)
(* The log carries the numeric action type. The types this slice maps    *)
(* are build, upgrade, transform, sell and research, in that order the   *)
(* values four through seven and seventeen in the action type            *)
(* enumeration of src/actions/action.gd. An executed line runs the       *)
(* design spec action of the same name; for upgrade and transform the    *)
(* line's second tower is the tower being replaced, and the design       *)
(* spec action runs on that tower, with the line's first tower checked  *)
(* as the tier or kind it produces.                                      *)
(*                                                                         *)
(* A rejected line runs no design spec action. The code's verify step    *)
(* checks more than the economy spec models (a build also checks the     *)
(* build position and, in both modes, that a stash copy exists, while    *)
(* the spec's build mode stash is inexhaustible), so a rejection does    *)
(* not prove the spec action was disabled. The rejected step therefore   *)
(* only asserts that the balances the line carries are exactly the       *)
(* balances the spec holds, and that nothing changes.                    *)
(*                                                                         *)
(* The wave income line carries only the gold before and after, plus     *)
(* the upkeep and interest parts of the payment. Preprocessing fills     *)
(* the tome and food fields of that line from the player's neighbouring  *)
(* economy lines, and the step asserts the two parts sum to the gold     *)
(* the payment added. The design spec's wave income action also pays     *)
(* tomes, which the line itself never shows.                             *)
(*                                                                         *)
(* Several economy-relevant lines are filtered out by preprocessing      *)
(* because they record a part of a step this slice already runs whole:   *)
(* the stash line fires inside a build or transform, before its economy  *)
(* line, and the balance clamped line fires inside whichever setter      *)
(* call clamped, whose effect is already inside that step's before and  *)
(* after balances. The lives line, the creep bounty line and the roll    *)
(* outcome are likewise not economy lines; their balance effects are     *)
(* the silent steps below.                                               *)
(*                                                                         *)
(* External gold and tome changes between economy lines (creep           *)
(* bounties, negative item and tower effects, tome grants and losses)    *)
(* have no economy line of their own in this slice. Silent steps cover   *)
(* exactly those three design spec actions, and each silent step must    *)
(* move one balance exactly onto the next line's before value for that   *)
(* balance, never past it and never away from it, so a silent step can   *)
(* never strand the behavior in a dead state that is not a validation    *)
(* failure. At most three silent steps may fall between two lines, one  *)
(* per balance. Food changes only through economy actions themselves,   *)
(* so no silent step moves food, and a gap whose food differs is a       *)
(* genuine validation failure. The wisdom selection is not bridged:      *)
(* it changes tomes and the food cap together and has no line, so a      *)
(* trace that selects wisdom between economy lines does not validate    *)
(* in this slice.                                                        *)
(***************************************************************************)
EXTENDS Economy, Sequences

CONSTANTS
    Trace,        \* sequence of preprocessed log lines (records, see cfg)
    TracePlayer   \* the player whose lines the trace holds

ASSUME TracePlayer \in Players

VARIABLES
    ln,         \* number of log lines consumed so far
    gapSilent   \* silent steps taken since the last consumed line

traceVars == <<gold, tomes, food, foodCap, owned, stash, elemLevel, wave,
               credits, bountyUsed, tomeCredits, tomeSink, rollsUsed,
               wisdomUsed, lives, finished, ln, gapSilent>>

economyVars == <<gold, tomes, food, foodCap, owned, stash, elemLevel,
                 wave, credits, bountyUsed, tomeCredits, tomeSink,
                 rollsUsed, wisdomUsed, lives, finished>>

\* The line the next trace step must consume.
Line == Trace[ln + 1]

BalancesBeforeMatch(p) ==
    /\ gold[p] = Line.goldBefore
    /\ tomes[p] = Line.tomesBefore
    /\ food[p] = Line.foodBefore

BalancesAfterMatch(p) ==
    /\ gold'[p] = Line.goldAfter
    /\ tomes'[p] = Line.tomesAfter
    /\ food'[p] = Line.foodAfter

\* The shared head of every line-consuming step: a line remains, and
\* it is the named event. AtTypedEvent adds the action type the line
\* must carry.
AtEvent(name) ==
    /\ ln < Len(Trace)
    /\ Line.event = name

AtTypedEvent(name, ty) ==
    /\ AtEvent(name)
    /\ Line.actionType = ty

\* The shared tail of every executed line: the balances after the
\* action are the ones the line carries, the silent budget resets,
\* and the line is consumed.
ExecutedLine ==
    /\ BalancesAfterMatch(Line.player)
    /\ gapSilent' = 0
    /\ ln' = ln + 1

\* The shared tail of a consumed line that asserts no after
\* balances: the silent budget resets and the line is consumed.
ConsumedLine ==
    /\ gapSilent' = 0
    /\ ln' = ln + 1

\* The shared head and tail of the silent steps: a line remains,
\* the traced player owns it, and the per-gap silent budget is not
\* yet spent.
SilentHead ==
    /\ ln < Len(Trace)
    /\ gapSilent < 3
    /\ Line.player = TracePlayer

SilentTail ==
    /\ UNCHANGED ln
    /\ gapSilent' = gapSilent + 1

TraceInit ==
    /\ Init
    /\ ln = 0
    /\ gapSilent = 0

\* An executed build line: the design spec's build action for the
\* line's kind, with the balances before and after asserted.
IsBuildExecuted ==
    /\ AtTypedEvent("economy_action_executed", 4)
    /\ BalancesBeforeMatch(Line.player)
    /\ Build(Line.player, Line.kind)
    /\ ExecutedLine

\* An executed upgrade line: the line's first tower is the new tier
\* the design spec's upgrade action produces from the replaced tower.
IsUpgradeExecuted ==
    /\ AtTypedEvent("economy_action_executed", 5)
    /\ Line.kind = UpgradeOf(Line.prevKind)
    /\ BalancesBeforeMatch(Line.player)
    /\ Upgrade(Line.player, Line.prevKind)
    /\ ExecutedLine

\* An executed transform line, random mode only, as in the code.
IsTransformExecuted ==
    /\ AtTypedEvent("economy_action_executed", 6)
    /\ BalancesBeforeMatch(Line.player)
    /\ Transform(Line.player, Line.prevKind, Line.kind)
    /\ ExecutedLine

\* An executed sell line.
IsSellExecuted ==
    /\ AtTypedEvent("economy_action_executed", 7)
    /\ BalancesBeforeMatch(Line.player)
    /\ Sell(Line.player, Line.kind)
    /\ ExecutedLine

\* An executed research line: no tower, gold and food unchanged,
\* tomes drop by the research cost of the current level.
IsResearchExecuted ==
    /\ AtTypedEvent("economy_action_executed", 17)
    /\ BalancesBeforeMatch(Line.player)
    /\ Research(Line.player)
    /\ ExecutedLine

\* A rejected line of any of the five types: an asserting stutter.
\* The balances the line carries are the balances the spec holds,
\* and no spec variable changes, per the header.
IsRejected ==
    /\ AtEvent("economy_action_rejected")
    /\ Line.actionType \in {4, 5, 6, 7, 17}
    /\ Line.goldAfter = Line.goldBefore
    /\ Line.tomesAfter = Line.tomesBefore
    /\ Line.foodAfter = Line.foodBefore
    /\ BalancesBeforeMatch(Line.player)
    /\ UNCHANGED economyVars
    /\ ConsumedLine

\* A wave income line: the design spec's wave income action, with
\* the gold before and after asserted and the upkeep and interest
\* parts asserted to sum to the gold the payment added.
IsWaveIncomePaid ==
    /\ AtEvent("wave_income_paid")
    /\ BalancesBeforeMatch(Line.player)
    /\ WaveIncome(Line.player)
    /\ Line.upkeep + Line.interest = Line.goldAfter - Line.goldBefore
    /\ ExecutedLine

\* Silent steps: external gold and tome changes, per the header.
\* Each one moves exactly one balance of the traced player exactly
\* onto the next line's before value for that balance, and each is
\* charged against the per-gap silent budget.
SilentBounty ==
    /\ SilentHead
    /\ Bounty(TracePlayer, Line.goldBefore - gold[TracePlayer])
    /\ SilentTail

SilentGoldDebit ==
    /\ SilentHead
    /\ GoldDebit(TracePlayer, gold[TracePlayer] - Line.goldBefore)
    /\ SilentTail

SilentTomeAdjust ==
    /\ SilentHead
    /\ TomeAdjust(TracePlayer, Line.tomesBefore - tomes[TracePlayer])
    /\ SilentTail

\* Once every line is consumed the behavior stutters here. A behavior
\* that can take no step before this point is a deadlock, which is how
\* TLC reports that the trace does not validate.
TraceDone ==
    /\ ln = Len(Trace)
    /\ UNCHANGED traceVars

TraceNext ==
    \/ IsBuildExecuted
    \/ IsUpgradeExecuted
    \/ IsTransformExecuted
    \/ IsSellExecuted
    \/ IsResearchExecuted
    \/ IsRejected
    \/ IsWaveIncomePaid
    \/ SilentBounty
    \/ SilentGoldDebit
    \/ SilentTomeAdjust
    \/ TraceDone

TraceSpec == TraceInit /\ [][TraceNext]_traceVars

TraceTypeOK ==
    /\ TypeOK
    /\ ln \in 0..Len(Trace)
    /\ gapSilent \in 0..3

(***************************************************************************)
(* Sample traces. Each is a preprocessed log of one player in the        *)
(* recorder's line format, one record per line, every record carrying    *)
(* every field (fields a line does not use hold a dummy value, and the   *)
(* rejected lines carry their one balance set as both before and         *)
(* after).                                                               *)
(*                                                                         *)
(* SampleTrace, build mode: the player builds one tower of the first     *)
(* kind and one of the third kind, tries to build the second kind and    *)
(* is rejected with too little gold, sells the first tower, earns a      *)
(* bounty of two gold that no economy line records, is paid wave         *)
(* income, researches one element level, and tries to upgrade the        *)
(* third kind and is rejected with too little gold.                      *)
(*                                                                         *)
(* RandomSampleTrace, random mode: the player builds the first kind      *)
(* from the stash, transforms it into the third kind of the other        *)
(* family, and sells that tower.                                         *)
(*                                                                         *)
(* BadTrace is SampleTrace with the gold after the second build          *)
(* changed from two to three, which no behavior of the design spec can   *)
(* produce, so its config must fail.                                     *)
(***************************************************************************)
SampleTrace ==
    << [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 4, kind |-> "A1", prevKind |-> "None", goldBefore |-> 15, goldAfter |-> 12, tomesBefore |-> 9, tomesAfter |-> 9, foodBefore |-> 0, foodAfter |-> 2, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 4, kind |-> "B1", prevKind |-> "None", goldBefore |-> 12, goldAfter |-> 2, tomesBefore |-> 9, tomesAfter |-> 5, foodBefore |-> 2, foodAfter |-> 5, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_rejected", player |-> TracePlayer, actionType |-> 4, kind |-> "A2", prevKind |-> "None", goldBefore |-> 2, goldAfter |-> 2, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 5, foodAfter |-> 5, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 7, kind |-> "A1", prevKind |-> "None", goldBefore |-> 2, goldAfter |-> 3, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 5, foodAfter |-> 3, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "wave_income_paid", player |-> TracePlayer, actionType |-> 0, kind |-> "None", prevKind |-> "None", goldBefore |-> 5, goldAfter |-> 7, tomesBefore |-> 5, tomesAfter |-> 7, foodBefore |-> 3, foodAfter |-> 3, level |-> 1, upkeep |-> 2, interest |-> 0],
       [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 17, kind |-> "None", prevKind |-> "None", goldBefore |-> 7, goldAfter |-> 7, tomesBefore |-> 7, tomesAfter |-> 5, foodBefore |-> 3, foodAfter |-> 3, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_rejected", player |-> TracePlayer, actionType |-> 5, kind |-> "B2", prevKind |-> "B1", goldBefore |-> 7, goldAfter |-> 7, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 3, foodAfter |-> 3, level |-> 0, upkeep |-> 0, interest |-> 0] >>

RandomSampleTrace ==
    << [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 4, kind |-> "A1", prevKind |-> "None", goldBefore |-> 15, goldAfter |-> 12, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 0, foodAfter |-> 2, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 6, kind |-> "B1", prevKind |-> "A1", goldBefore |-> 12, goldAfter |-> 4, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 2, foodAfter |-> 3, level |-> 0, upkeep |-> 0, interest |-> 0],
       [event |-> "economy_action_executed", player |-> TracePlayer, actionType |-> 7, kind |-> "B1", prevKind |-> "None", goldBefore |-> 4, goldAfter |-> 11, tomesBefore |-> 5, tomesAfter |-> 5, foodBefore |-> 3, foodAfter |-> 0, level |-> 0, upkeep |-> 0, interest |-> 0] >>

BadTrace ==
    [SampleTrace EXCEPT ![2] =
        [SampleTrace[2] EXCEPT !.goldAfter = 3]]

=============================================================================
