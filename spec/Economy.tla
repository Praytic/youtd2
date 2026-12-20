--------------------------- MODULE Economy ---------------------------
(***************************************************************************)
(* YouTD2 economy: scope item 2.                      *)
(*                                                                         *)
(* Source inventory (clone at 0c5aeb8, read 2026-12-17):                   *)
(*   src/player/player.gd          - gold centiunits, tomes, food, income  *)
(*   src/player/team.gd            - shared lives, game-lose               *)
(*   src/player/tower_stash.gd     - buildable tower counts                *)
(*   src/actions/action_build_tower.gd / action_upgrade_tower.gd /         *)
(*     action_sell_tower.gd / action_transform_tower.gd /                  *)
(*     action_research_element.gd / action_select_wisdom_upgrades.gd       *)
(*   src/game_scene/build_tower.gd - enough_resources_for_tower checks     *)
(*   src/singletons/properties/tower_properties.gd - cost/food/tome/sell   *)
(*   src/enums/game_mode.gd        - sell ratios 0.5 build, 0.75 random    *)
(*   data/tower_properties.csv     - 690 towers, 235 families              *)
(*                                                                         *)
(* Textbook model: each player holds gold/tomes/food, a team holds lives;  *)
(* build/upgrade/sell/transform exchange resources for towers at fixed    *)
(* prices, wave income and bounties credit gold, research spends tomes,    *)
(* leaked creeps debit lives. Nothing goes negative and no cycle of       *)
(* tower transactions creates gold.                                        *)
(*                                                                         *)
(* Deviations from the textbook model, enumerated from the code:           *)
(*  E1. Non-negativity is by silent clamping, not by checks. _set_gold_    *)
(*      centi clamps to [0, 999999*100] and _set_tomes to [0, 999999];     *)
(*      spend_gold/spend_tomes/add_tomes never fail. Any caller that      *)
(*      skips a verify (item/tower effects call give_gold with negative   *)
(*      amounts, e.g. pocket_emporium -500, crimson_wyrm -value;          *)
(*      builder_feeble_fender add_tomes(-45)) silently floors at 0 and    *)
(*      destroys the excess debit. Credits above the cap are likewise    *)
(*      destroyed. Conservation below is therefore an inequality.         *)
(*  E2. Gold is integer centiunits; add/spend round the float amount to    *)
(*      the nearest centi (roundi(amount*100)). Tower costs are whole     *)
(*      gold (CSV int), so tower transactions are exact; fractional       *)
(*      bounties/effects are abstracted as whole-gold credits/debits.      *)
(*  E3. Upgrade and transform verify against the FULL cost of the new      *)
(*      tower (enough_gold_for_tower(new_id); no credit for the refund    *)
(*      execute is about to pay). A player who can afford the net         *)
(*      difference but not the full price cannot upgrade/transform.        *)
(*  E4. Upgrade and transform verify tome affordability of the new tower   *)
(*      but execute never spends tomes (transform comments that tome      *)
(*      costs are 0 in random mode; upgrade has no such comment and runs   *)
(*      in build mode too). The same tomes can satisfy every upgrade.      *)
(*      Sell never refunds tomes. Tome spend happens only on build and    *)
(*      research.                                                          *)
(*  E5. Upgrade execute does not adjust food at all. This is sound only   *)
(*      because rarity (hence food cost 2/3/4/6 and tome cost 0/4/10/25   *)
(*      by rarity) is constant within every family in the current CSV     *)
(*      (checked: 235 families, 0 mixed-rarity). A future mixed-rarity    *)
(*      family would drift food from the sum over owned towers, and a     *)
(*      later sell could then hit remove_food_for_tower's below-0 error   *)
(*      return, which leaves food unchanged while the sell completes.     *)
(*  E6. Refund-then-spend is sequential with clamping between: upgrade    *)
(*      add_gold(prev_cost) then spend_gold(new_cost); transform           *)
(*      give_gold(refund) then spend_gold(new_cost). Near the gold cap    *)
(*      part of the refund is clamped away and the full price is still    *)
(*      spent. Modeled with ClampGold applied at each step.                *)
(*  E7. Sell price is floor(cost * ratio), ratio 0.5 build / 0.75 random.  *)
(*      Transform refund is floor(prev_cost * 1.0) same family,            *)
(*      floor(prev_cost * 0.75) different family; transform is random-     *)
(*      mode only and consumes a stash copy of the new tower, including    *)
(*      transforming a tower into itself or a cheaper same-family tier     *)
(*      (verify forbids neither). Build consumes a stash copy only in      *)
(*      random mode; in build mode the stash is inexhaustible.             *)
(*  E8. Food cap can be lowered below current food (modify_food_cap        *)
(*      clamps only the cap to [0, 300]; builder_maverick -20). Food       *)
(*      itself is not reduced, so food > cap is reachable and blocks       *)
(*      builds until towers are sold. add_food_for_tower above cap is an   *)
(*      error return that does not stop the build, but verify makes it     *)
(*      unreachable on the build/transform paths.                          *)
(*  E9. Wave income (per player, on wave_finished): upkeep                 *)
(*      floor((20 + 2*level) * income_rate), interest                      *)
(*      floor(min(whole_gold * interest_rate, 1000)) with rates 1.0/0.05   *)
(*      initially and modifiable by effects (abstracted fixed here),      *)
(*      plus 8 tomes. Income gold is excluded from gold_farmed; every      *)
(*      other add_gold/give_gold (sell, refunds, bounties, negative       *)
(*      effects) counts toward gold_farmed, which is a statistic only      *)
(*      and not modeled as state.                                          *)
(* E10. Lives are a team float starting at 100 with NO upper clamp          *)
(*      (wisdom +20*wisdom_multiplier, iron maiden +50 and regen, hobbit   *)
(*      +2 can exceed 100). modify_lives floors at 0 and triggers          *)
(*      game-lose once (_finished_the_game guard); later grants can raise  *)
(*      lives above 0 again without un-finishing. Portal damage per leak  *)
(*      is a float formula (2.5 * size multiplier * hp-ratio factor /      *)
(*      team size; final-wave boss 100, challenge creeps 0), abstracted    *)
(*      here as a bounded integer debit; wave/creep lifecycle is scope 3.  *)
(* E11. ActionSelectWisdomUpgrades.execute has no idempotence guard: it    *)
(*      grants tomes/food-cap/lives bonuses every time it executes. The    *)
(*      UI sends it once (after builder selection); the spec models that   *)
(*      caller discipline with wisdomUsed and flags the missing guard.     *)
(*      Research verify checks max element level and affordability;        *)
(*      research cost is 20 + current level tomes.                         *)
(* E12. Failed verifies are pure no-ops (UI error only): no partial        *)
(*      spend. The spec models only successful executions; ownership      *)
(*      checks (tower.get_player() == player) mean a player's economy      *)
(*      interacts with others only through shared team lives.              *)
(*                                                                         *)
(* Scale: amounts are divided by ~10 from the game (initial gold 70 ->     *)
(* InitGold, tomes 90, food cap 55, lives 100, caps 999999) so TLC can     *)
(* exhaust the state space and reach the clamps. Ratios, floors, order     *)
(* of operations, and verify-vs-execute asymmetries are preserved.         *)
(* Tower kinds: A1/A2 one common family (food 2, tomes 0), B1/B2 one       *)
(* uncommon family (food 3, tomes 4 in build mode, 0 in random).           *)
(***************************************************************************)
EXTENDS Naturals, Integers, FiniteSets, TLC

CONSTANTS
    Players,       \* set of player identifiers (one team)
    Mode,          \* "Build" or "Random" (E7)
    InitGold, MaxGold,
    InitTomes, MaxTomes,
    InitFoodCap, MaxFoodCap,
    InitLives,
    MaxWave,       \* bound: wave_finished payouts per player
    MaxBounty,     \* bound: total external gold credits per player
    InitStash,     \* stash copies of each kind at start (random mode)
    MaxRolls       \* bound: extra stash copies rolled per player

ASSUME Mode \in {"Build", "Random"}
ASSUME Players # {}

Kinds == {"A1", "A2", "B1", "B2"}

Cost(k)      == CASE k = "A1" -> 3  [] k = "A2" -> 14
                  [] k = "B1" -> 10 [] k = "B2" -> 18
FoodCost(k)  == IF k \in {"A1", "A2"} THEN 2 ELSE 3
TomeCost(k)  == IF Mode = "Random" THEN 0
                ELSE IF k \in {"A1", "A2"} THEN 0 ELSE 4
Family(k)    == IF k \in {"A1", "A2"} THEN "A" ELSE "B"
UpgradeOf(k) == CASE k = "A1" -> "A2" [] k = "B1" -> "B2" [] OTHER -> "None"
SellPrice(k) == IF Mode = "Build" THEN Cost(k) \div 2
                ELSE (3 * Cost(k)) \div 4
TransformRefund(prev, new) ==
    IF Family(prev) = Family(new) THEN Cost(prev)
    ELSE (3 * Cost(prev)) \div 4

Clamp(x, hi)  == IF x < 0 THEN 0 ELSE IF x > hi THEN hi ELSE x
ClampGold(x)  == Clamp(x, MaxGold)
ClampTomes(x) == Clamp(x, MaxTomes)
ClampCap(x)   == Clamp(x, MaxFoodCap)

VARIABLES
    gold,        \* gold[p]: whole gold (centiunits abstracted, E2)
    tomes,       \* tomes[p]
    food,        \* food[p]: maintained counter, not derived (E5, E8)
    foodCap,     \* foodCap[p]
    owned,       \* owned[p][k]: towers of kind k owned by p
    stash,       \* stash[p][k]: buildable copies (random mode, E7)
    elemLevel,   \* elemLevel[p]: researched element level (one element)
    wave,        \* wave[p]: wave_finished payouts received
    credits,     \* ghost: external gold credited pre-clamp (bounty+income)
    bountyUsed,  \* ghost: bounty budget consumed (bound bookkeeping)
    tomeCredits, \* ghost: external tomes credited pre-clamp
    tomeSink,    \* ghost: tomes actually spent on builds + research (E4)
    rollsUsed,   \* ghost: stash copies rolled (bound bookkeeping)
    wisdomUsed,  \* wisdomUsed[p]: caller sent wisdom action once (E11)
    lives,       \* team lives (E10)
    finished     \* team game-lose already triggered (E10)

vars == <<gold, tomes, food, foodCap, owned, stash, elemLevel, wave,
          credits, bountyUsed, tomeCredits, tomeSink, rollsUsed,
          wisdomUsed, lives, finished>>

\* A player can afford kind k when both the gold and the tome price
\* fit the current balances (the verify shared by Build, Upgrade and
\* Transform; what each execute then spends differs, see E3/E4).
CanAfford(p, k) == gold[p] >= Cost(k) /\ tomes[p] >= TomeCost(k)

OwnedCost(p) == Cost("A1") * owned[p]["A1"] + Cost("A2") * owned[p]["A2"]
              + Cost("B1") * owned[p]["B1"] + Cost("B2") * owned[p]["B2"]
OwnedFood(p) == FoodCost("A1") * owned[p]["A1"] + FoodCost("A2") * owned[p]["A2"]
              + FoodCost("B1") * owned[p]["B1"] + FoodCost("B2") * owned[p]["B2"]
KindCount(counts) == counts["A1"] + counts["A2"] + counts["B1"] + counts["B2"]
OwnedCount(p) == KindCount(owned[p])
StashCount(p) == KindCount(stash[p])

Init ==
    /\ gold = [p \in Players |-> InitGold]
    /\ tomes = [p \in Players |-> InitTomes]
    /\ food = [p \in Players |-> 0]
    /\ foodCap = [p \in Players |-> InitFoodCap]
    /\ owned = [p \in Players |-> [k \in Kinds |-> 0]]
    /\ stash = [p \in Players |-> [k \in Kinds |-> InitStash]]
    /\ elemLevel = [p \in Players |-> 0]
    /\ wave = [p \in Players |-> 0]
    /\ credits = [p \in Players |-> 0]
    /\ bountyUsed = [p \in Players |-> 0]
    /\ tomeCredits = [p \in Players |-> 0]
    /\ tomeSink = [p \in Players |-> 0]
    /\ rollsUsed = [p \in Players |-> 0]
    /\ wisdomUsed = [p \in Players |-> FALSE]
    /\ lives = InitLives
    /\ finished = FALSE

\* Build: verify gold/tomes/food/stash, then food, gold, tomes, stash
\* (order in code; only the clamps could observe it, and verify keeps
\* every spend within balance, so the net effect is exact).
Build(p, k) ==
    /\ CanAfford(p, k)
    /\ food[p] + FoodCost(k) <= foodCap[p]
    /\ Mode = "Random" => stash[p][k] > 0
    /\ gold' = [gold EXCEPT ![p] = gold[p] - Cost(k)]
    /\ tomes' = [tomes EXCEPT ![p] = tomes[p] - TomeCost(k)]
    /\ tomeSink' = [tomeSink EXCEPT ![p] = tomeSink[p] + TomeCost(k)]
    /\ food' = [food EXCEPT ![p] = food[p] + FoodCost(k)]
    /\ owned' = [owned EXCEPT ![p][k] = owned[p][k] + 1]
    /\ stash' = [stash EXCEPT ![p][k] =
                     IF Mode = "Random" THEN stash[p][k] - 1 ELSE stash[p][k]]
    /\ UNCHANGED <<foodCap, elemLevel, wave, credits, bountyUsed,
                   tomeCredits, rollsUsed, wisdomUsed, lives, finished>>

\* Upgrade to next tier of same family: verify FULL new cost and tome
\* affordability (E3, E4); execute refunds prev cost (clamped, E6),
\* spends new cost, spends no tomes, adjusts no food (E5).
Upgrade(p, k) ==
    /\ UpgradeOf(k) # "None"
    /\ owned[p][k] > 0
    /\ LET new == UpgradeOf(k) IN
       /\ CanAfford(p, new)
       /\ food[p] + FoodCost(new) - FoodCost(k) <= foodCap[p]
       /\ gold' = [gold EXCEPT ![p] =
                       ClampGold(gold[p] + Cost(k)) - Cost(new)]
       /\ owned' = [owned EXCEPT ![p][k] = owned[p][k] - 1,
                                 ![p][new] = owned[p][new] + 1]
    /\ UNCHANGED <<tomes, food, foodCap, stash, elemLevel, wave, credits,
                   bountyUsed, tomeCredits, tomeSink, rollsUsed,
                   wisdomUsed, lives, finished>>

\* Sell: no resource verify beyond ownership; gold credited (clamped),
\* food removed, tomes never refunded (E4, E7).
Sell(p, k) ==
    /\ owned[p][k] > 0
    /\ gold' = [gold EXCEPT ![p] = ClampGold(gold[p] + SellPrice(k))]
    /\ food' = [food EXCEPT ![p] = food[p] - FoodCost(k)]
    /\ owned' = [owned EXCEPT ![p][k] = owned[p][k] - 1]
    /\ UNCHANGED <<tomes, foodCap, stash, elemLevel, wave, credits,
                   bountyUsed, tomeCredits, tomeSink, rollsUsed,
                   wisdomUsed, lives, finished>>

\* Transform (random only): verify stash copy, FULL new cost, tome
\* affordability (vacuous in random), net food; execute swaps food,
\* refunds by family (clamped, E6), spends full cost, no tomes,
\* consumes the stash copy (E7). prev = new is allowed by the code.
Transform(p, prev, new) ==
    /\ Mode = "Random"
    /\ owned[p][prev] > 0
    /\ stash[p][new] > 0
    /\ CanAfford(p, new)
    /\ food[p] - FoodCost(prev) + FoodCost(new) <= foodCap[p]
    /\ gold' = [gold EXCEPT ![p] =
                    ClampGold(gold[p] + TransformRefund(prev, new))
                    - Cost(new)]
    /\ food' = [food EXCEPT ![p] =
                    food[p] - FoodCost(prev) + FoodCost(new)]
    /\ owned' = IF prev = new THEN owned
                ELSE [owned EXCEPT ![p][prev] = owned[p][prev] - 1,
                                   ![p][new] = owned[p][new] + 1]
    /\ stash' = [stash EXCEPT ![p][new] = stash[p][new] - 1]
    /\ UNCHANGED <<tomes, foodCap, elemLevel, wave, credits, bountyUsed,
                   tomeCredits, tomeSink, rollsUsed, wisdomUsed, lives,
                   finished>>

\* Research one element level: cost 2 + level at this scale (20 + level
\* in game, E11); bounded at level 2 here.
Research(p) ==
    /\ elemLevel[p] < 2
    /\ tomes[p] >= 2 + elemLevel[p]
    /\ tomes' = [tomes EXCEPT ![p] = tomes[p] - (2 + elemLevel[p])]
    /\ tomeSink' = [tomeSink EXCEPT ![p] = tomeSink[p] + 2 + elemLevel[p]]
    /\ elemLevel' = [elemLevel EXCEPT ![p] = elemLevel[p] + 1]
    /\ UNCHANGED <<gold, food, foodCap, owned, stash, wave, credits,
                   bountyUsed, tomeCredits, rollsUsed, wisdomUsed, lives,
                   finished>>

\* Wave finished payout (E9, scaled): upkeep 2 + wave\div5 stands for
\* floor((20 + 2*level) * 1.0) / 10, interest gold\div20 for 5% of whole
\* gold (the 1000 cap and, at MaxGold = 18, any nonzero interest are
\* unreachable at this scale; the term is kept for shape), tomes +2
\* for +8.
WaveIncome(p) ==
    /\ wave[p] < MaxWave
    /\ LET income == 2 + (wave[p] + 1) \div 5 + gold[p] \div 20 IN
       /\ gold' = [gold EXCEPT ![p] = ClampGold(gold[p] + income)]
       /\ credits' = [credits EXCEPT ![p] = credits[p] + income]
    /\ tomes' = [tomes EXCEPT ![p] = ClampTomes(tomes[p] + 2)]
    /\ tomeCredits' = [tomeCredits EXCEPT ![p] = tomeCredits[p] + 2]
    /\ wave' = [wave EXCEPT ![p] = wave[p] + 1]
    /\ UNCHANGED <<food, foodCap, owned, stash, elemLevel, bountyUsed,
                   tomeSink, rollsUsed, wisdomUsed, lives, finished>>

\* External gold credit: creep bounty, item/tower effects (E2).
Bounty(p, amt) ==
    /\ amt \in 1..2
    /\ bountyUsed[p] + amt <= MaxBounty
    /\ gold' = [gold EXCEPT ![p] = ClampGold(gold[p] + amt)]
    /\ credits' = [credits EXCEPT ![p] = credits[p] + amt]
    /\ bountyUsed' = [bountyUsed EXCEPT ![p] = bountyUsed[p] + amt]
    /\ UNCHANGED <<tomes, food, foodCap, owned, stash, elemLevel, wave,
                   tomeCredits, tomeSink, rollsUsed, wisdomUsed, lives,
                   finished>>

\* External gold debit with no verify: negative give_gold effects (E1).
\* The clamp floors at 0; the excess debit is destroyed.
GoldDebit(p, amt) ==
    /\ amt \in 1..2
    /\ gold[p] > 0
    /\ gold' = [gold EXCEPT ![p] = ClampGold(gold[p] - amt)]
    /\ UNCHANGED <<tomes, food, foodCap, owned, stash, elemLevel, wave,
                   credits, bountyUsed, tomeCredits, tomeSink, rollsUsed,
                   wisdomUsed, lives, finished>>

\* External tome credit/debit with no verify (builder/item effects, E1):
\* add_tomes(65), add_tomes(-45), book items, wisdom aside.
TomeAdjust(p, amt) ==
    /\ amt \in {-2, 2}
    /\ \/ amt > 0 /\ tomeCredits[p] < 4
       \/ amt < 0 /\ tomes[p] > 0
    /\ tomes' = [tomes EXCEPT ![p] = ClampTomes(tomes[p] + amt)]
    /\ tomeCredits' = [tomeCredits EXCEPT ![p] =
                           IF amt > 0 THEN tomeCredits[p] + amt
                           ELSE tomeCredits[p]]
    /\ UNCHANGED <<gold, food, foodCap, owned, stash, elemLevel, wave,
                   credits, bountyUsed, tomeSink, rollsUsed, wisdomUsed,
                   lives, finished>>

\* Food-cap change from builder/item/wisdom effects; cap clamps, food
\* does not, so food can exceed the cap afterwards (E8).
ModifyFoodCap(p, delta) ==
    /\ delta \in {-2, 2}
    /\ ClampCap(foodCap[p] + delta) # foodCap[p]
    /\ foodCap' = [foodCap EXCEPT ![p] = ClampCap(foodCap[p] + delta)]
    /\ UNCHANGED <<gold, tomes, food, owned, stash, elemLevel, wave,
                   credits, bountyUsed, tomeCredits, tomeSink, rollsUsed,
                   wisdomUsed, lives, finished>>

\* Random-mode wave roll adds a stash copy (bounded).
RollTower(p, k) ==
    /\ Mode = "Random"
    /\ rollsUsed[p] < MaxRolls
    /\ stash' = [stash EXCEPT ![p][k] = stash[p][k] + 1]
    /\ rollsUsed' = [rollsUsed EXCEPT ![p] = rollsUsed[p] + 1]
    /\ UNCHANGED <<gold, tomes, food, foodCap, owned, elemLevel, wave,
                   credits, bountyUsed, tomeCredits, tomeSink, wisdomUsed,
                   lives, finished>>

\* Wisdom selection bonuses combined (tomes +4, food cap +2, lives +1
\* at this scale), sent
\* once by the UI; execute itself is unguarded (E11).
Wisdom(p) ==
    /\ ~wisdomUsed[p]
    /\ wisdomUsed' = [wisdomUsed EXCEPT ![p] = TRUE]
    /\ tomes' = [tomes EXCEPT ![p] = ClampTomes(tomes[p] + 4)]
    /\ tomeCredits' = [tomeCredits EXCEPT ![p] = tomeCredits[p] + 4]
    /\ foodCap' = [foodCap EXCEPT ![p] = ClampCap(foodCap[p] + 2)]
    /\ lives' = lives + 1
    /\ UNCHANGED <<gold, food, owned, stash, elemLevel, wave, credits,
                   bountyUsed, tomeSink, rollsUsed, finished>>

\* Leaked creep debits team lives (E10); hitting 0 finishes the game
\* once. Portal damage abstracted to 1..2 at this scale.
Leak(dmg) ==
    /\ dmg \in 1..2
    /\ lives > 0
    /\ lives' = IF lives - dmg < 0 THEN 0 ELSE lives - dmg
    /\ finished' = (finished \/ lives' = 0)
    /\ UNCHANGED <<gold, tomes, food, foodCap, owned, stash, elemLevel,
                   wave, credits, bountyUsed, tomeCredits, tomeSink,
                   rollsUsed, wisdomUsed>>

\* Lives grant (iron maiden, hobbit): no upper clamp (E10), and it can
\* raise lives after the game already finished.
GrantLives ==
    /\ lives < InitLives + 2
    /\ lives' = lives + 1
    /\ UNCHANGED <<gold, tomes, food, foodCap, owned, stash, elemLevel,
                   wave, credits, bountyUsed, tomeCredits, tomeSink,
                   rollsUsed, wisdomUsed, finished>>

Next ==
    \/ \E p \in Players, k \in Kinds : Build(p, k)
    \/ \E p \in Players, k \in Kinds : Upgrade(p, k)
    \/ \E p \in Players, k \in Kinds : Sell(p, k)
    \/ \E p \in Players, a, b \in Kinds : Transform(p, a, b)
    \/ \E p \in Players : Research(p)
    \/ \E p \in Players : WaveIncome(p)
    \/ \E p \in Players, amt \in 1..2 : Bounty(p, amt)
    \/ \E p \in Players, amt \in 1..2 : GoldDebit(p, amt)
    \/ \E p \in Players, amt \in {-2, 2} : TomeAdjust(p, amt)
    \/ \E p \in Players, d \in {-2, 2} : ModifyFoodCap(p, d)
    \/ \E p \in Players, k \in Kinds : RollTower(p, k)
    \/ \E p \in Players : Wisdom(p)
    \/ \E dmg \in 1..2 : Leak(dmg)
    \/ GrantLives

Spec == Init /\ [][Next]_vars

PlayerSymmetry == Permutations(Players)

(***************************************************************************)
(* Safety properties.                                                      *)
(***************************************************************************)

\* Balances never negative and never above their clamps (E1). This is
\* the scope statement "gold, lives, income never negative", with the
\* mechanism named: clamping, not checking.
NonNegInv ==
    /\ \A p \in Players :
           /\ gold[p] \in 0..MaxGold
           /\ tomes[p] \in 0..MaxTomes
           /\ food[p] >= 0
           /\ foodCap[p] \in 0..MaxFoodCap
    /\ lives >= 0

\* No tower-transaction cycle creates gold: gold plus the full cost
\* value of owned towers never exceeds the starting gold plus external
\* credits (bounty + wave income). Sell/transform/upgrade refunds are
\* all <= the surrendered tower's cost, and clamping only destroys
\* value (E1, E6, E7), so the inequality is the exact statement.
GoldConservationInv ==
    \A p \in Players :
        gold[p] + OwnedCost(p) <= InitGold + credits[p]

\* Tomes: balance plus everything ever sunk into builds/research never
\* exceeds starting tomes plus external tome credits. Upgrade/transform
\* hold-but-don't-spend (E4) and sell-no-refund are inside this bound.
TomeConservationInv ==
    \A p \in Players :
        tomes[p] + tomeSink[p] <= InitTomes + tomeCredits[p]

\* The maintained food counter always equals the sum over owned towers.
\* This rests on rarity being constant within families (E5); if the CSV
\* ever mixes rarity inside a family, Upgrade breaks this invariant and
\* TLC on a mixed table would show it.
FoodEqInv ==
    \A p \in Players : food[p] = OwnedFood(p)

\* Stash plus owned towers never exceed what was dealt plus rolled:
\* build/upgrade preserve the total, sell/transform decrease it (E7).
StashConservationInv ==
    Mode = "Random" =>
        \A p \in Players :
            StashCount(p) + OwnedCount(p)
                <= 4 * InitStash + rollsUsed[p]

\* Lives: 0 lives means the game has finished (E10). The converse is
\* false by design: grants after finishing raise lives again.
LivesInv ==
    lives = 0 => finished

TypeOK ==
    /\ gold \in [Players -> 0..MaxGold]
    /\ tomes \in [Players -> 0..MaxTomes]
    /\ food \in [Players -> 0..MaxFoodCap]
    /\ foodCap \in [Players -> 0..MaxFoodCap]
    /\ DOMAIN owned = Players
    /\ \A p \in Players : owned[p] \in [Kinds -> 0..4]
    /\ DOMAIN stash = Players
    /\ \A p \in Players : stash[p] \in [Kinds -> 0..(InitStash + MaxRolls)]
    /\ elemLevel \in [Players -> 0..2]
    /\ wave \in [Players -> 0..MaxWave]
    /\ credits \in [Players -> 0..(MaxBounty + 3 * MaxWave)]
    /\ bountyUsed \in [Players -> 0..MaxBounty]
    /\ tomeCredits \in [Players -> 0..(4 + 2 * MaxWave + 4)]
    /\ tomeSink \in [Players -> 0..(InitTomes + 4 + 2 * MaxWave + 4)]
    /\ rollsUsed \in [Players -> 0..MaxRolls]
    /\ wisdomUsed \in [Players -> BOOLEAN]
    /\ lives \in 0..(InitLives + 3 + Cardinality(Players))
    /\ finished \in BOOLEAN

\* Action properties: game-lose is once-only and irreversible (E10);
\* ghost accounting never decreases.
FinishedMonotonicProp ==
    [][finished => finished']_vars

GhostMonotonicProp ==
    [][\A p \in Players :
           /\ credits[p] <= credits'[p]
           /\ tomeSink[p] <= tomeSink'[p]]_vars

=============================================================================
