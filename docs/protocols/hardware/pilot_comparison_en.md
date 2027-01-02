# One pine, two dendrometers: the comparison planned for 2027

I am a programmer, not a forester. In spring 2027 I plan to put a home-made dendrometer next to a TOMST on one pine. The first comparison covers summer 2027; if the owner of the tree agrees, both instruments will stay on it for longer. These are the rules I will judge mine by, written before any data. **Please tell me what is wrong with them.**

An AI agent proposed the limits and I approved them on 23 December 2026. On 29 December I approved keeping the one exception to "fail" below; its exact numbers are the agent's choice. On 31 December I approved four full visits, and "no answer" if people steal or break the instrument; the exact days, the photo condition and the rule that an earlier fail stands are the agent's. On 2 January 2027 I approved two changes: "no month below 0.5" now means any 30 days in a row too, and the season starts later if my sensor goes up late; the minimum of 20 days in those 30 and the merged visit below are the agent's. The mistakes are mine. The code that applies them has been public since 24 December and changes together with the rules: [sensor](../../../firmware/scripts/bench/11_tomst_rhythm.py), [logger](../../../firmware/scripts/bench/08_logger_readout.py). A commit date is set by its author, so the versions of this page and of that code from the end of December 2026 also carry [independent timestamps](timestamps/README.md), and the version of 2 January 2027 is to be stamped the same way; the earlier dates rest on git alone. As of 2 January 2027 nothing is mounted, and the tree is not agreed yet.

## What stands on the tree

| | Mine | Reference |
|---|---|---|
| Sensor | linear potentiometer, 10 mm travel, on a steel frame; noise and friction not measured yet | TOMST Point Dendrometer |
| Held by | one smooth titanium rod, 6 mm, pushed 40 mm into a drilled hole; friction only | its own screw |
| Reading | every 30 minutes, kept in its own memory | every 15 minutes |

One pine in Ukraine, probably *Pinus sylvestris*. Both tips touch the living bark, with the dead bark removed, at the same height, about 10 cm apart. Each tip sits about 5 cm above its own hole. Species, diameter and height will be added here once the tree is agreed.

## The rule

I judge how the stem moves, not how much it grows. The season is 1 May – 31 August 2027, in four windows of about a month; each score is the median of all the windows, and if one of them has too few days to score (fewer than 20 pairs of neighbouring days, the agent's choice), the answer is "undecided". I plan to mount my sensor by 30 April; up to 5 May it is still judged on the full season. Later than that, a short gap in the record could leave too few days to score May, so the season is shorter: mounted 6–31 May, it starts on 1 June (three windows); mounted in June, it starts on 1 July (two windows); after 30 June I do not judge it this summer, and the answer is "undecided". What counts is the first day it stands on the stem, even if I move it later, and nothing it recorded before that day is used. That day is my own word, and a later one could hide a bad May, so the code prints how many earlier readings it dropped and from which dates. The limits stay the same, and the result page will say how many months were judged.

| | Pass (all needed) | Fail (one is enough) |
|---|---|---|
| **Day to day:** rank correlation of the changes in the daily mean | 0.6 or more | below 0.2 |
| **Within the day:** correlation of the half-hourly values, day by day, median day | 0.8 or more, and never below 0.5 in any window or in any 30 days in a row | below 0.5 |
| **Median daily range** in both instruments | 40 µm or more | never fails by itself |

Below 40 µm the sensor cannot pass; it can still fail day to day. One exception to "fail": if my sensor runs opposite to the TOMST (day to day −0.6 or lower, or below 0.2 with −0.5 or lower within the day), the code gives no verdict, because that looks like swapped wires or a wrong sign, and I will say so. Everything else is "undecided", and I will say why.

Why any 30 days: a sensor that goes silent for a month across two windows spoils only half of each, so the windows alone can miss it. I tried this on pairs of different pines in one forest [2], making one sensor of each pair record a flat line for 30 days. On the worst start date almost half of the pairs still passed, though only 3 or 4 of the 94 possible dates let more than 1 % through; with this check none passed. Pairs of working sensors passed as often as before: 75 % in 2025 and 86 % in 2024. Up to two silent weeks can still pass. A stretch counts if at least 20 of its 30 days can be scored. A bad stretch by itself only takes away the pass ("undecided"); the fail limits still apply to the median of the windows.

My logger's clock is first shifted, week by week, to match the TOMST by the temperature both record, never by stem movement. If its quartz clock works, I also compute the result without the shift; if the two verdicts differ, the answer is "undecided".

The logger is judged separately, from mounting to 31 August. It passes with at least 90 % of readings, no gap over 7 days and the same battery. It fails under 75 %, with a gap over 21 days or a dead battery. Its clock is judged only if the quartz works: it must then stay within 1 hour to pass, and more than 3 hours off is a fail. Every read-out restarts the logger, and a restart could revive one that hung, so the result page will say how many there were. If people steal or break the instrument, the answer is "no answer", not a fail, but only if a photo taken before I touch anything shows it; a fail that came earlier stays a fail. It is also "no answer" if the tree or the permission is taken away; that condition is the agent's.

## Where the rule is weak

1. **Real instruments may not pass it.** In a US study, a TOMST and an Ecomatik stood on the same maple and fir stems [1]. From June to August 2024, 13 of 24 pairs reached 0.6 day to day; the lowest was 0.202. The fail limit was lowered from 0.3 to 0.2 after a look at those pairs.
2. **0.6 is also a low bar.** *Different* pines in one Swiss forest score about 0.85 [2]. I found no open data from two instruments on one Scots pine.
3. **40 µm may be out of reach.** In open TOMST data from the SCBI plot in the USA [3], mostly broadleaved trees, the median daily range was 9 µm; three white pines gave 2–27 µm over five seasons. I may change this limit before 1 May 2027, in a public commit that says why. By then the TOMST may already have weeks of data from this pine, so that commit must also say whether anyone had looked at them (that condition is the agent's).
4. **Heat can look like a daily wave.** My code does not correct either series for temperature. Before mounting, the frame will spend some nights outdoors with its tip on a titanium block, to show how far it moves by itself; my limit is 0.3 µm per °C.
5. **The rod or frame may creep.** I will check this with a caliper on four full visits: the day the frame goes up, 3–4 weeks later, 22–30 June and 1–10 September. One reading is good to about ±0.3 mm, so I would see only a large slip. If the frame goes up after 25 May, the second and the third visit become one, 3–4 weeks after the frame. Between the full visits I may read the logger by cable twice; otherwise I only look and touch nothing, unless something breaks; the result page will count such extra visits.
6. **A late start proves less.** A pass then covers two or three months, not four. It is also harsher: one silent month fails my sensor in 41–42 % of the pairs I tried with two windows, against 4–9 % with three and 2–7 % with four [2]. Growth before my sensor goes up is recorded by the TOMST alone.

## What it cannot show

- A pass means that one cheap sensor followed one TOMST on one tree for one summer. It says nothing about other trees, other years or reliability.
- A fail means that the two disagree, not which one is wrong.
- Growth is reported, not judged: next to a hole it may be the tree's answer to the wound, and on one *Pinus radiata* stem, working sensors 10 cm apart differed by up to 52 % [4].

## Three questions

- Have you had two identical dendrometers on one stem? How much did their readings differ?
- What daily range do you usually see on Scots pine in summer, in µm?
- Which limit above would you change, and why?

Oleksii Lukin, hello@silkennet.com

[1] Tourville, Lineman & Murray 2025, report to the Forest Ecosystem Monitoring Cooperative, doi:10.18125/o821u0; my calculation.
[2] Zweifel et al. 2026, Pfynwald VPDrought experiment (TreeNet), EnviDat, doi:10.16904/envidat.751, CC BY 4.0; my calculation: May–August 2025, 249 pairs of 53 pines under the same watering. The silent-month tests used more pines and a second year: 392 pairs of 68 pines from 2025 and 346 pairs of 64 pines from 2024 (2024: the same authors' long series, doi:10.16904/envidat.778), each pair counted twice, once with either pine as the reference.
[3] github.com/SCBI-ForestGEO/AutoDendrometers, May–August 2022–2026; my calculation.
[4] Sellier & Ségura 2020, *Annals of Forest Science* 77:85, doi:10.1007/s13595-020-00991-9.

This page mirrors two rulings of 23 December 2026, one of 29 December, one of 31 December and one of 2 January 2027 in [`01_03 §4`](../../01_03_Node_Rulings.md), in Ukrainian; if they differ, the rulings count, in the last version [stamped](timestamps/README.md) before 1 May 2027, not a later one. The result will fill [this page](pilot_september_page.md), also in Ukrainian.
