---------------------------- MODULE Parasite ----------------------------
EXTENDS Integers, Sequences

\* Slumbering Parasite (abilities 103..106), family 121.
\* src/towers/tower_behaviors/afflicted_obelisk.gd: get_tier_stats, on_damage.
\* Two hits at seconds 0 and 1 refresh a single visual buff. Each keeps its
\* own level and three-second timeout. Nature damage taken starts at 1.0
\* (src/unit/unit.gd) and is represented in basis points. A target queued
\* for deletion stays observable here, but Utils.unit_is_valid rejects it.
\* We check the Decay attack request, not mitigation or downstream damage.

Cases == [tier : 1..4, first : 1..30, second : 1..30, lost : {3, 4, 6}]
Case(t, a, b, loss) == [tier |-> t, first |-> a, second |-> b, lost |-> loss]
Bonus(t, level) == <<250, 300, 350, 400>>[t] + level * <<5, 6, 7, 8>>[t]
Initial == [sec |-> -1, pending |-> <<>>, nature |-> 10000,
            strikes |-> 0, seen |-> 0]

Advance(c, s) ==
    LET now == s.sec + 1
        due == IF s.pending = <<>> THEN FALSE ELSE Head(s.pending).due = now
        hit == now < 2
        add == Bonus(c.tier, IF now = 0 THEN c.first ELSE c.second)
        fire == due /\ now < c.lost
    IN [sec |-> now,
        pending |-> IF hit THEN Append(s.pending, [due |-> now + 3, amount |-> add])
                    ELSE IF due THEN Tail(s.pending) ELSE s.pending,
        nature |-> IF hit THEN s.nature + add
                   ELSE IF fire THEN s.nature - Head(s.pending).amount ELSE s.nature,
        strikes |-> IF fire THEN s.strikes + 1 ELSE s.strikes,
        seen |-> IF fire THEN s.nature ELSE s.seen]

VARIABLES scenario, state
vars == <<scenario, state>>
Init == /\ scenario \in Cases
        /\ state = Initial
Next == /\ state.sec < 5
        /\ state' = Advance(scenario, state)
        /\ UNCHANGED scenario
Spec == Init /\ [][Next]_vars

\* Independent closed form: each tier adds one basis point per level
\* and 50 to the base. Count only deadlines before invalidation.
Amount(level) == (4 + scenario.tier) * (50 + level)
Fired(at) == state.sec >= at /\ at < scenario.lost
TypeOK == /\ scenario \in Cases
          /\ state.sec \in -1..5
          /\ Len(state.pending) \in 0..2
          /\ state.nature \in 10000..11280
          /\ state.strikes \in 0..2
TimedStrikesInv ==
    state.strikes = (IF Fired(3) THEN 1 ELSE 0) + (IF Fired(4) THEN 1 ELSE 0)
NatureBalanceInv ==
    state.nature = 10000
        + (IF state.sec >= 0 /\ ~Fired(3) THEN Amount(scenario.first) ELSE 0)
        + (IF state.sec >= 1 /\ ~Fired(4) THEN Amount(scenario.second) ELSE 0)
StrikeBeforeRemovalInv ==
    state.seen = CASE state.strikes = 0 -> 0
                   [] state.strikes = 1 -> 10000 + Amount(scenario.first) + Amount(scenario.second)
                   [] OTHER -> 10000 + Amount(scenario.second)
TimersDrainedInv == state.sec >= 4 => state.pending = <<>>
=============================================================================
