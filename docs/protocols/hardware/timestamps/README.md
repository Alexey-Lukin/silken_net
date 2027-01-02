# Independent timestamps: the rule existed before the data

> Сторонні позначки часу на правило пілота (одна сосна, саморобний дендрометр поруч із TOMST) і на код, що його застосовує. Стан робіт — [`00_07`](../../../00_07_Action_Plan_Tracker.md) HW.54.

We say the rules of the [one-pine comparison](../pilot_comparison_en.md) were written before any measurement. A git commit date is set by its author, so it proves nothing to a stranger. These files do: each `.ots` ties the SHA-256 of one file to a block of the Bitcoin chain through [OpenTimestamps](https://opentimestamps.org), a free public service we do not control.

## What is stamped

Nine files since 2 January 2027, eight before. One folder per date; a stamp fits only the version in the commit named here, not a later one.

- The rule: the [comparison page](../pilot_comparison_en.md), the [rulings it mirrors](../../../01_03_Node_Rulings.md) (Ukrainian, section 4) and the [empty result page](../pilot_september_page.md) (Ukrainian). Since 2 January 2027 also the [frame sheet](../pilot_frame_sheet.md) (Ukrainian): its section 4 holds the rule for one watering of the pine in September.
- The code: [logger](../../../../firmware/scripts/bench/08_logger_readout.py), [sensor scale](../../../../firmware/scripts/bench/10_dendro_cal.py), [sensor against TOMST](../../../../firmware/scripts/bench/11_tomst_rhythm.py), [outdoor test of the frame](../../../../firmware/scripts/bench/12_frame_zero.py), [chart](../../../../firmware/scripts/bench/13_september_chart.py).

| Folder | Commit with the stamped versions | State |
|---|---|---|
| [`2026-12-29`](2026-12-29/) | [`6a5f63972`](https://github.com/Alexey-Lukin/silken_net/commit/6a5f63972) | in Bitcoin blocks 982158, 982160, 982168 and 982183; the first is dated 29 December 2026, 11:31 UTC. All eight proofs were checked that evening against block headers from a public explorer (blockstream.info), not our own node |
| [`2026-12-30`](2026-12-30/) | [`08ce5e3cc`](https://github.com/Alexey-Lukin/silken_net/commit/08ce5e3cc) | in Bitcoin blocks 982218, 982224 and 982233; the first is dated 29 December 2026, 22:41 UTC, already 30 December in Ukraine. All eight proofs were checked on 30 December the same way. Five of the eight files had changed since the first folder: the rulings, both pages, the logger and the TOMST script |
| [`2026-12-31`](2026-12-31/) | [`923b8dfa6`](https://github.com/Alexey-Lukin/silken_net/commit/923b8dfa6) | in Bitcoin blocks 982504 and 982512; the first is dated 31 December 2026, 19:16 UTC. All eight proofs were checked that evening the same way. Six of the eight files had changed since the second folder: the rulings, both pages, the logger, the sensor scale and the TOMST script |
| [`2027-01-02`](2027-01-02/) | [`075d1cc91`](https://github.com/Alexey-Lukin/silken_net/commit/075d1cc91) | in Bitcoin block 982748, dated 2 January 2027, 09:22 UTC. All nine proofs were checked that day the same way. All but one of the eight earlier files had changed since the third folder; only the sensor scale had not |

## How to check one

1. Open the folder in the table and download the proof. Its name is the name of the stamped file plus `.ots`, for example `pilot_comparison_en.md.ots`.
2. Get the stamped file exactly as it was. On GitHub, open the commit from the table, choose "Browse files", open the file and press "Download raw file". Or, with git: `git show <commit>:docs/protocols/hardware/pilot_comparison_en.md > pilot_comparison_en.md`. For another file, change the path and the name; the paths are in the links above. Do not use this command in Windows PowerShell older than 7.4: it changes the bytes, and the check will fail.
3. On [opentimestamps.org](https://opentimestamps.org), drop the `.ots` file first, then the file from step 2. A good answer names a Bitcoin block and a date: the file existed, exactly as it is, by that date. Or use the official client, which needs your own Bitcoin node: put both files in one folder and run `ots verify pilot_comparison_en.md.ots`.

A fresh stamp is "pending" for some hours, until a block takes it. Until then it rests on the word of the calendar servers. A block's date is set by its miner and can be off by an hour or two, so read it as the day, not the minute.

## What it does not prove

- Who wrote the file, or that the rule is a good one.
- When the readings were taken. The stamp dates the rule; the dates of the data rest on the data files of both instruments.
- That no other version exists. A dishonest author could stamp ten rules in private and later show the one that fits. The public git history does not rule this out: it shows only what the author published. What you can check is that this rule was public, and the only one named here, before the season began.
