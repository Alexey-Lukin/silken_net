#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""08_logger_readout.py — [bench:logger-journal] зчитування журналу логера пілота П3 з UTC хоста (FW.70).

Календар логера не пишемо (⚖️ founder 2026-11-26, «(г) Якорі зчитування» — docs/03_01 §12.4):
мітки журналу — секунди годинника пристрою, а UTC дає ЯКІР — рядок `#S,<секунди пристрою>,…`
консолі, поруч із яким хост ставить власний UTC. Три режими:

  capture  RST біля плати → банер `#S` → скрипт одразу шле `D` (вікно чекає першого байта 5 с),
           пише кожен рядок у файл, а після кожного `#S` — `#H,<UTC хоста>`; на `#E` шле `Q`. Код: 0 дамп
           цілий · 1 аргументи чи порт · 2 плата відповіла помилкою · 3 банера чи кінця дампа немає · 4 дамп неповний.
  map      УСІ файли захоплень у порядку часу → один CSV вимірів з UTC: кільце тримає ≈ 180 діб
           на каденсі 30 хв, тож старіші виміри зшивають із попередніх візитів за спільною парою.

  judge    ті самі файли + мить, коли на дереві став датчик, → межі ⚖️ 2026-12-23: запис (частка міток на сітці пристрою,
           найдовша перерва) і елемент; датчик і мороз — окремими рядками. Код: 0 пройшов ·
           2 не обчислено · 3 вирішує founder · 4 провал · 5 ще рано.

Як `map` ставить UTC — і де відмовляє (`NA`, не вигадане значення):
  · епохи живлення: календар скидається разом із backup-доменом (втрата живлення, зміна джерела
    RTC) і стартує знову з 2000-01-01, тож межа — якір BOOT із кодом POWER_ON або із секундами
    ≤ попереднього запису, якір TIME_SET, будь-який інший запис із секундами < попереднього
    (заголовок сторінки `#P` несе сітковий час і сам «попереднім» не стає). Перед кроком назад може
    стояти порваний dw, який кремній видав за «одну виправлену помилку» (за нашим розрахунком для коду
    (72,64) — ≈ 28 % випадкового вмісту; RM0461 §3.3.3): сміття без `#X`. Його видно за стрибком —
    справжній останній dw стоїть упритул за попереднім, а сміттєвий слот — далі за каденс, — і тоді
    його позначено битим; епоха триває, лише якщо без нього кроку назад немає і код скиду — не POWER_ON;
  · якір зчитування (перший у файлі) — ОСТАННІЙ епосі, якщо дамп цілий і якір не менший за її
    останній запис мінус каденс/4; якір раннього файла — лише епосі, де стоїть ОСТАННЯ ПАРА
    вимірів останньої епохи того самого захоплення разом із seq сторінки, на якій вона лежить
    (хоч один показ — не NA, дамп цілий; той самий предикат попереджає в `capture`): інакше не
    доведено, що живлення між ними не зникало;
  · два якорі одного файла (банер і рядок стану `D`) мусять погоджуватись до 2 с — інакше файл
    без якоря;
  · мапа — ламана через УСІ доведені якорі епохи, рознесені ≥ 6 год (`linear` — їх два, `piecewise` —
    більше, поза крайніми — `…-extrap`), тож кожен візит звужує похибку часу, — і лише якщо
    швидкість годинника на кожному відрізку правдоподібна для джерела (`--clock lsi`: LSI
    29.5–34 кГц при подільниках на 32 кГц → −7.8…+6.25 %; `lse`: ±200 ppm); інакше — якорі
    суперечать (найімовірніше, чужа епоха) і `NA`;
  · один якір (або ближчі за 6 год) — сталий зсув лише з `--clock lse`; на LSI швидкість без
    другого якоря невідома, і UTC — `NA`.
  · джерело годинника кожна епоха бере з останнього поля `#S` своїх захоплень (0 — LSI, 1 — кварц, 2 — LSI
    після відмови кварцу; firmware/common/rtc_source.h), і `--clock` тоді не потрібен: `lse` поверх LSI — відмова,
    а `lsi` поверх кварцу `map` приймає з попередженням і позначкою `@lsi` у стовпчику `map` — так дістає UTC ряд,
    де кварц часом стояв (швидкість поза ±200 ppm); кварцова епоха з одним якорем лишається зі сталим зсувом. Поля
    немає в жодному файлі епохи — `--clock`, типово LSI.

    08_logger_readout.py --plan
    08_logger_readout.py capture --port /dev/cu.usbserial-XXX --out install.txt
    08_logger_readout.py judge install.txt mount_1.txt mount_2.txt readout_1.txt … --mounted 2027-04-17T15:00+03:00
    08_logger_readout.py map install.txt readout_1.txt … readout_N.txt --out pilot.csv
    08_logger_readout.py --selftest

Стелі, названі вголос:
  · на LSI швидкість годинника залежить від температури, тож мапа бреше посередині між двома
    візитами (≈ 1 % різниці частот — години на місяць): що частіші візити, то менше; на LSE сталий
    зсув дрейфує на хвилини за сезон; надрукована швидкість — середня на відрізку, не крива;
  · елемент, що сів до ПЕРШОГО візиту, лишає епоху з одним якорем — на LSI весь її UTC `NA`;
  · шов стоїть на спільних вимірах двох дампів, і пізніший цілий мусить нести все, що ряд мав від першого з
    них; інакше це збіг (удома шток обох плат стоїть на упорі), і ряд порвано так само, як без жодного спільного
    (суцільні `#X`, кільце затерло спільне, інша плата), — звіт каже «РЯД ПОРВАНО». До останнього цілого дампа
    попередньої плати дерево — її, з тишею включно, а виміри наступної до тієї миті домашні й відкинуті, як і її
    епохи без UTC, яких після тієї миті не застав жоден файл: тому нову зчитують того ж дня. Дня заміни файли
    не кажуть: старій платі дамп знімають перед самою заміною, а домашніх файлів — її після заміни й нової до
    неї — сюди не дають: короткий буває тотожний install.txt першої. Нова плата — та, чий журнал починається зі
    сторінки 0. Не з неї — кільце вже оберталось, і це читається тією самою платою, чиє спільне воно затерло: усе
    в ній — з дерева. Запасну, що обернула кільце ще вдома (≈ 180 діб під живленням) чи має мертву першу сторінку,
    від неї не відрізнити: тишу старої тоді доведено й далі, а домашні виміри запасної лишаються в ряді;
  · зняту плату на дерево не повертають: котра з двох коли стояла, файли не кажуть. Коли їхні файли в часі
    перемішані, рядок «запис» не каже «пройшов», а провал у ньому міг припасти на час, коли стояла інша; повернули —
    судити відрізками, кожен за файлами плати, що стояла, з --mounted і --until того відрізка;
  · якір — ±1 с (секунди `#S` цілі) і за умови, що годинник хоста синхронізовано (NTP);
  · brownout без скиду backup-домену теж дає межу (BOOT із POWER_ON) — ціна обережності:
    епоха, що насправді тривала, ділиться, і половина без якоря дістає `NA` (`judge` лічить її далі тим самим календарем);
  · межу не видно, якщо попередня епоха коротша за час від увімкнення до першого запису
    наступної, а BOOT цієї наступної не записався або несе не POWER_ON (після ввімкнення був
    ще скид до першої пари): їх зіллє;
  · сміттєвий dw без стрибка слота, два сміттєві поспіль чи останній у дампі лишаються вимірами;
  · якір, знятий уже після втрати живлення, якої дамп того захоплення не показує, плутається з
    епохою свого ключа, коли нова епоха до якоря прожила не менше, ніж стара до ключової пари
    (мінус каденс/4) — тому якір встановлення беруть одразу після першої пари й далі живлення не
    переривають; гейт швидкості ловить це лише тоді, коли розрив великий;
  · ключова пара разом із seq сторінки повториться в чужій епосі лише після обгортки 8-бітного
    seq (роки на каденсі 30 хв); тоді лишається гейт швидкості, а вікно LSI пропускає розбіжність
    епох до ≈ 2–4 тижнів на сезоні ≈ 170 діб;
  · епоха, що не дочекалась візиту (дві втрати живлення між візитами; елемент просів, ожив і сів), якоря не
    має: мапа UTC їй не дає (NA), а `judge` затискає її між сусідніми, останню — до миті, коли плату ввімкнено
    знову. Скільки було темряви, відомо, де саме — ні, тож вирок лише той, що однаковий для крайніх місць і
    рівного поділу; є епоха LSI з одним якорем — ще й для кожної швидкості паспортної смуги. Секунди, що йдуть
    далі за попередню епоху, — просідання, календар тривав. Та коли вона молода (до двох діб), так само виглядає
    й новий календар, що переріс її в петлі скидів, — тоді вирок мусить пережити обидва прочитання; петлі, довшої
    за дві доби, не припускаємо. На розриві ряду місця такій епосі немає — «не обчислено»;
  · рядок із прапорцем «час виставлено» = 1 береться як UTC календаря лише в епосі, де якоря
    немає (у пілоті календар не пише ніхто — прапорець 0);
  · дамп без `#E` або з битим рядком — CSV пишеться, код виходу 2, а якір зчитування не
    призначається (обрізаний дамп міг не дійти до епохи, якій він належить); `capture` такий
    дамп відкидає й просить повтор. Код 2 — і тоді, коли ряд порвано.

Залежність: capture — pyserial (RUNBOOK §0, рядок «Python»); map і --selftest — лише stdlib (Python 3.9 теж).
Паритет із прошивкою: `make -C firmware/test logger_readout` — цей самотест і розбір справжнього
виводу консолі образу (firmware/test/logger_readout_parity.py).
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import datetime as dt
import io
import re
import resource
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from statistics import median
from unittest import mock

REASON_BOOT = 0
REASON_TIME_SET = 1
RESET_POWER_ON, RESET_PIN = 1, 2   # firmware/common/reset_cause.h — SILKEN_RESET_…; PIN — кнопка на шнурі
RESET_NAMES = {1: "живлення", 2: "кнопка чи порт", 3: "програмний", 4: "ПЕС", 6: "HardFault"}   # там само
TRACK_EDGE = (100, 65420)    # показ (0…65520) на упорі доріжки: обрив землі датчика чи шток поза ходом
# «Показ стрибає»: межа кроку між СУСІДНІМИ показами (каденс 30 хв), ≈ 100 мкм за масштабом продавця. `[вибір]` машини 2026-12-24;
# нашої сосни в підставі немає — після перших діб на дереві звузити (--jump). Шум: на межі проходу стенда (2σ = 5 мкм) σ ≈ 16
# відліків, 3σ різниці двох показів ≈ 70. Стовбур: сосни Pfynwald (TreeNet, 142 дерево-сезони, ряди чищені) — раз на 996 тис.
# кроків, а звичайний крок (медіана за 25 діб) — 7–38 відліків, більший за шумнішого датчика. Сирі TOMST інших порід (SCBI, із
# зимою) — від трьох разів в 1 % відтинків по 25 діб, 3 % по 77 і 8 % по 170 (сезон `judge`): довгий ряд сам набирає випадкових
# кроків, тож рядок називає перший і останній день. Менше за JUMP_FEW кроків (доба) — судити рано.
JUMP, JUMP_MANY, JUMP_FEW = 650, 3, 48
MIN_LINEAR_SPAN_S = 6 * 3600
CAL0 = 946684800             # 2000-01-01 — звідси календар RTC іде після втрати живлення
DEFAULT_CAD_MIN = 30
ANCHOR_AGREE_S = 2.0
# Межі швидкості годинника пристрою проти хоста: LSI 29.5–34 кГц (DS13105) при подільниках образу
# mini на 32 кГц (soldier_lora_e5.c MX_RTC_Init) · LSE — запас понад допуск кварцу.
RATE_BOUNDS = {"lsi": (29.5 / 32.0 - 1.0, 34.0 / 32.0 - 1.0), "lse": (-200e-6, 200e-6)}
CLOCK_OF = {"0": "lsi", "1": "lse", "2": "lsi"}  # останнє поле `#S` — коди firmware/common/rtc_source.h
# Межі провалу логера пілота — ⚖️ founder 2026-12-23 (docs/01_03 §4 ⊕ «П3 — критерій провалу логера й
# дати монтажу пілота»). Правити там, не тут. Мороз — `[вибір]` машини, логера не судить.
JUDGE_UNTIL = "2027-09-01T00:00:00+03:00"        # «до 31 серпня 2027» включно, за Києвом
REC_PASS, REC_FAIL = 0.90, 0.75
GAP_PASS_D, GAP_FAIL_D = 7.0, 21.0
FROST_MIN_H = 100.0
LSI_WANDER = 0.01        # хід LSI між візитами, частка (стеля в шапці: «≈ 1 % різниці частот»)
YOUNG_S = 2 * 86400      # `[вибір]` машини: скидів, частіших за каденс, довше поспіль не припускаємо (squeeze)
FIELDS = ("utc_unix", "utc_iso", "board_s", "epoch", "map", "reading", "temp_c", "clock")
# Форми рядка дампа — LogJ_Format (firmware/common/logger_journal.h): показ — ціле або NA,
# температура — пів-градуси, `#X` — 16 hex. Рядок поза формою — битий, не вимір.
READING = re.compile(r"NA|\d{1,5}")
TEMP = re.compile(r"NA|-?\d{1,2}\.[05]")
HEX16 = re.compile(r"[0-9a-f]{16}")

PLAN = """\
— план зчитування логера П3 (RUNBOOK §6, «Журнал логера на кремнії») —
Файли дерева, від install.txt, — у теці пілота, не в репозиторії (він публічний): mkdir -p ~/pilot_2027; cd ~/pilot_2027.
У кожному новому вікні спершу: export PATH="$HOME/miniforge3/bin:$PATH" — інакше capture не знайде pyserial.
Команди пп. 2–5 — звідти, скрипти — повним шляхом: python3 ~/silken_net/firmware/scripts/bench/08_logger_readout.py …
1. FT232BL на TX2/RX2 (J1-13/14) і GND, 115200 8N1, у Mac — раніше за живлення плати, з Mac — після
   нього (RUNBOOK §6, «День плати mini»); образ із циклом запису (до фліпу —
   soldier_lora_e5_cycle, після — soldier_lora_e5; 00_07 FW.70); журнал стенду стерти ДО останньої
   прошивки (сторінки 104–121, команда — RUNBOOK §6), інакше стендові епохи займуть кільце. Того ж дня записати
   SHA теки збірки, git rev-parse --short=12 HEAD: плата його не каже.
2. Встановлення — удома, ПІСЛЯ останньої прошивки (з тим джерелом RTC, з яким логер іде на
   дерево): увімкнути елементом, дочекатись першої ПАРИ вимірів із показом (≥ 2 каденси: перший
   вимір живе в RAM до другого; датчик під'єднано — пара `NA,NA` якорем не годиться), тоді
     08_logger_readout.py capture --port <порт> --out install.txt                  + RST
   Ще до цього натиснути шток УСЕРЕДИНУ, як тисне ріст: показ росте чи падає — записати, це знак масштабу
   для 11_tomst_rhythm.py. Далі живлення не переривати до дерева: втрата живлення скидає календар, а якір без пари
   тієї самої епохи мапер не призначає.
3. Кожне зчитування біля дерева — у цьому порядку, в бланк «Візит» (docs/protocols/hardware/pilot_field_forms.html):
   а. Фото «як знайшов» — ДО будь-якого дотику, з точки зйомки (бланк «Монтаж», с. 1).
   б. TOMST — ПЕРШИМ: без його ряду датчик судити ні з чим. Час телефона й ноутбука — поруч: ними датовано два файли.
      «Show micrometres» у Lolly — щоразу однаково: файл одиниці не називає, а плутанина — множник 3.7.
   в. Спершу USB у ноутбук, тоді шнур у порт (знімати навпаки): хвости — на шнурі.
      Напруга елемента — лише зміряти, ДО кнопки (після неї плата бере міліампери, і на морозі справний показав би ≈ 3.2 В):
      мультиметр на постійній напрузі, червоний щуп — на хвіст «+» шнура, чорний — на хвіст GND. 3.4–3.7 В — добре; 3.0–3.4 — на
      спаді, крок е цим візитом або найближчим; нижче 3.0 — цим ([вибір] машини за кривими Saft, док. 31064-2-0923). Рівна
      напруга — не запас: LS 14500 тримає її ≈ 90 % ємності.
   г. 08_logger_readout.py capture --port <порт> --out readout_<дата>.txt   + кнопка на сервісному шнурі, кришки не відкривати.
      Чи стрибає показ від попередньої кнопки, каже сам; якщо її тоді ніхто не тиснув, намок порт, і весь ряд судить judge (п. 4).
   ґ. Рама й стрижень (docs/protocols/hardware/pilot_frame_sheet.md §6), спершу поміряти, тоді поправляти: виліт стрижня, смола на
      стику з корою, кільце калюсу, фото гирла збоку крізь щілину під рамою. Сповзання (⚖️ founder 2026-12-23; там само й у
      бланку — як читати): штангенциркулем на 200 мм від кінця гвинта TOMST до риски на пластині; нахил її плоского боку —
      чи не провернулась; від корпусу KTR до краю пластини. Перші два — по пʼять разів, щоразу знявши прилад (⚖️ делеговано
      2026-12-25; присуд 2026-12-23 просив один). Обхват уздовж верху ременя коробки — двічі. Виліт у сезон росту ховає
      сповзання, менше за приріст. Обхват нашої й сусідніх сосен на 1.7 м —
      вже перед відʼїздом, тією самою рулеткою: бланк, п. 12 і с. 5 (⚖️ founder 2026-12-29).
   д. Дріт, півтори хвилини, — ОСТАННЯ кнопка, коли рами вже ніхто не торкнеться:
      07_ktr_stand.py --port <порт> --interval 2 --count 45 --compare tree_set_2.csv --out visit_<дата>.csv
      Перші 10 с не чіпати, тоді по 20 с легко ворушити кабель біля датчика, затиску й коробки. ⚠️ — що робити, каже сам рядок.
      Зовсім тихий обрив видно лише вдома (п. 5).
   е. Елемент міняти лише ПІСЛЯ г: заміна скидає календар, і без файла, знятого перед нею, ряд від минулого візиту втрачає
      точний час (на LSI кожен 1 % ходу — 6 год за 25 діб). Годину записати, і не раніше ніж за 45 хв — ще один capture, з першою
      парою нової епохи: інакше на LSI без часу лишиться й вона. Елемент сів, і г не йде, — міняти одразу. Запасний — у
      пластиковому футлярі, ⛔ не разом із ключами й свердлами; кришку відкривати лише всуху.
   є. Плату міняти запасною — теж лише ПІСЛЯ г: тишу старої доводить тільки її цілий файл (мовчить — дати свіжий елемент і ще раз). З
      нової — capture не раніше ніж за 45 хв. День записати; домашніх файлів — нової до заміни, старої після — до списку п. 4 не давати.
      Зняту на дерево не повертати: котра з двох коли стояла, файли не кажуть. Повернули — judge і map окремо на кожен відрізок, лише з
      файлами плати, що стояла: --mounted — коли поставили, --until — її останній capture перед зняттям.
   Коли. Монтаж — два виїзди (⚖️ founder 2026-12-24): спершу отвори, стрижень і TOMST — без логера, потім рама, датчик і
   коробка; встигне коробка — усе одним днем. Перше зчитування — за 2–4 тижні відтоді, як став датчик: доти UTC
   тримається на одному якорі, і елемент, що сяде раніше, забере час усього ряду. Тому в день датчика — два захоплення:
   mount_1.txt — ДО рами, щойно коробка біля дерева (мовчить — датчика не ставити), і mount_2.txt через 45 хв після останнього
   натискання кнопки (пара лягає в журнал на 31-й хвилині); install.txt зняти щонайменше за 6 год до них.
   ⛔ Далі — не рідше ніж раз на 5 місяців: кільце тримає ≈ 180 діб і затирає НАЙСТАРІШЕ, тобто початок росту; частіше —
   точніший час (на LSI — помітно).
4. Ще біля дерева, до відʼїзду — чи тримаються межі присуду 2026-12-23 (вирок — після 31 серпня 2027). Файли — ЗАВЖДИ всі, у
   порядку часу:
     08_logger_readout.py judge install.txt mount_1.txt mount_2.txt readout_<дата1>.txt … --mounted <дата>T<година>+03:00
   (--mounted — день, коли став ДАТЧИК, другий виїзд, і година після останньої кнопки: бланк «Монтаж»; день отворів додав би тижні
   «перерви»; пояс — +02:00 до 28 березня, +03:00 після; кварц це чи LSI, каже сам файл).
   Добре: «запис … пройшов», «живлення не зникало» (міняв елемент — «скидались: 1»), «без показу 0», «показ не стрибає»,
   слів «на упорі» немає; «ЛОГЕР: проміжно» — норма до осені.
5. Того ж вечора — дві копії: файли захоплень, visit_….csv, файл TOMST і фото бланка — у теку пілота й листом собі. Логера й TOMST
   не стирати, доки не прочитано обидві. Тоді мапа, з тими самими файлами:
     08_logger_readout.py map install.txt mount_1.txt mount_2.txt readout_<дата1>.txt … readout_<датаN>.txt --out pilot.csv
   «РЯД ПОРВАНО» у звіті — між візитами кільце затерло спільне або міняли плату. Без файлів захоплень журнал має лише секунди
   пристрою.
   Датчик стоїть ≥ 3 тижні — проба проти TOMST:
     11_tomst_rhythm.py --logger pilot.csv --tomst data_*.csv --um-per-reading <мкм на відлік зі стенда, ЗІ ЗНАКОМ: ≈ 0.15, не 6.5> \\
       --start <день після монтажу> --end <день перед візитом>
   Дивитись лише на «добовий розмах»: у датчика й TOMST він одного порядку. Вироку цієї проби не читати.
"""


# ── розбір ────────────────────────────────────────────────────────────────────

def _ints(fields: list[str]) -> list[int] | None:
    try:
        return [int(f) for f in fields]
    except ValueError:
        return None


def parse_capture(text: str) -> dict:
    """Текст захоплення → якорі [(секунди пристрою, UTC хоста)], джерело годинника (`lsi` · `lse` — перше, яке файл
    назвав: якорем іде перший `#S`; None — поля немає ніде) і ОСТАННІЙ дамп {records, end (число з `#E` або None),
    bad (нерозібрані рядки)}."""
    anchors: list[tuple[int, float]] = []
    clocks: list[str | None] = []
    dumps: list[dict] = []
    cur: dict | None = None
    pending_s: int | None = None
    for raw in text.splitlines():
        line = raw.strip()
        if "#S," in line:
            line = line[line.find("#S,"):]   # сміттєвий байт скиду перед банером
        if not line or line.startswith("# "):
            continue
        p = line.split(",")
        if p[0] == "#S":
            v = _ints(p[1:2])
            pending_s = v[0] if v else None
            clocks.append(CLOCK_OF.get(p[9]) if len(p) > 9 else None)
            cur = {"records": [], "end": None, "bad": 0, "pg": None}   # банер і `D` починають рядком стану
            dumps.append(cur)
        elif p[0] == "#H" and len(p) == 2 and pending_s is not None:
            with contextlib.suppress(ValueError):   # битий UTC хоста — якоря немає
                anchors.append((pending_s, float(p[1])))
            pending_s = None
        elif cur is None:
            continue
        elif p[0] == "#E":
            v = _ints(p[1:2])
            cur["end"] = v[0] if v else -1
        elif p[0] == "#R":
            v = _ints(p[1:]) if len(p) == 6 else None
            if v:
                cur["records"].append({"kind": "anchor", "reason": v[0], "code": v[1], "s": v[2], "cad": v[4]})
            else:
                cur["bad"] += 1
        elif p[0] == "#P":
            v = _ints(p[1:]) if len(p) == 5 else None
            if v:
                cur["records"].append({"kind": "page", "s": v[1], "cad": v[3], "pg": v[0]})
                cur["pg"] = v[0]                    # seq сторінки — фізична тотожність записів під нею
            else:
                cur["bad"] += 1
        elif p[0] == "#X":
            if len(p) == 2 and HEX16.fullmatch(p[1]):
                cur["records"].append({"kind": "corrupt"})
            else:
                cur["bad"] += 1
        elif p[0] in ("OK", "ERR", "?") or p[0].startswith("#"):
            continue
        else:
            v = _ints(p[0:2]) if len(p) == 4 else None
            if v and v[1] in (0, 1) and READING.fullmatch(p[2]) and TEMP.fullmatch(p[3]):
                cur["records"].append({"kind": "meas", "s": v[0], "tv": v[1] == 1,
                                       "reading": p[2], "temp": p[3], "pg": cur["pg"]})
            else:
                cur["bad"] += 1
    full = [d for d in dumps if d["records"] or d["end"] is not None]
    return {"anchors": anchors, "clock": next((c for c in clocks if c), None),
            "dump": full[-1] if full else {"records": [], "end": None, "bad": 0, "pg": None}}


def dump_whole(d: dict) -> bool:
    return d["end"] is not None and d["end"] == len(d["records"]) + d["bad"] and not d["bad"]


def missed_pages(records: list[dict]) -> int:
    """Скільки сторінок кільця бракує в цілому дампі: номер `#P` лічить відкриття (8 біт), і стрибок понад одиницю — сторінка, яку
    журнал обійшов: не стирається чи не бере заголовка (шапка firmware/common/logger_journal.h)."""
    seq = [r["pg"] for r in records if r["kind"] == "page"]
    return sum(max(0, (seq[n] - seq[n - 1]) % 256 - 1) for n in range(1, len(seq)))


def split_epochs(records: list[dict]) -> list[list[dict]]:
    """Записи дампа → епохи живлення (межі й виняток для порваного dw — шапка)."""
    epochs: list[list[dict]] = [[]]
    top: list[int] = []      # найбільша секунда епохи після кожного запису; −1 — ще жодної
    n_ok: list[int] = []     # вимірів епохи до запису включно
    for r in records:
        ep, s = epochs[-1], r.get("s")
        boot = r["kind"] == "anchor" and r["reason"] == REASON_BOOT
        if s is not None and top and top[-1] >= 0:
            cut = (boot and r["code"] == RESET_POWER_ON) or (r["kind"] == "anchor" and r["reason"] == REASON_TIME_SET)
            if cut or s < top[-1] or (boot and s <= top[-1]):
                k = len(ep)          # останній dw епохи: один-два виміри поспіль
                while k > 0 and len(ep) - k < 2 and ep[k - 1]["kind"] == "meas" and (cut or ep[k - 1]["s"] >= s):
                    k -= 1
                junk = 0 < k < len(ep) and n_ok[k - 1] > 0 and ep[k]["s"] > top[k - 1] + cad_s(ep)
                cut = cut or not junk or top[k - 1] > s
                if junk:
                    for i in range(k, len(ep)):
                        ep[i], top[i], n_ok[i] = {"kind": "corrupt"}, top[k - 1], n_ok[k - 1]
            if cut:
                epochs.append([])
                top, n_ok = [], []
        epochs[-1].append(r)
        prev = top[-1] if top else -1
        top.append(max(prev, s) if s is not None and r["kind"] != "page" else prev)   # `#P` — сітковий час, не годинник
        n_ok.append((n_ok[-1] if n_ok else 0) + (r["kind"] == "meas"))
    return [e for e in epochs if e]


def cad_s(epoch: list[dict]) -> int:
    cads = [r["cad"] for r in epoch if r.get("cad")]
    return 60 * (cads[-1] if cads else DEFAULT_CAD_MIN)


def meas_key(r: dict) -> tuple:
    return (r["pg"], r["s"], r["tv"], r["reading"], r["temp"])


def install_key(dump: dict) -> tuple[list[tuple] | None, str]:
    """Ключ якоря встановлення — остання пара вимірів останньої епохи цілого дампа, хоч один
    показ не NA (спільний предикат `capture` і `map`). → (ключ, '') або (None, чому ні)."""
    if not dump_whole(dump):
        return None, "дамп неповний або битий"
    own = split_epochs(dump["records"])
    pair = [r for r in (own[-1] if own else []) if r["kind"] == "meas"][-2:]
    if len(pair) < 2:
        return None, "в останній епосі немає пари вимірів (перший вимір живе в RAM до другого)"
    if all(r["reading"] == "NA" for r in pair):
        return None, "у парі немає показу (датчик не під'єднано?)"
    return [meas_key(r) for r in pair], ""


def temp_missing(key: list[tuple]) -> bool:
    """Пара з показом, але без температури. Якорем вона годиться, та термометр біля рами після монтажу
    вже не полагодиш, а без нього не судяться ні мороз, ні годинник."""
    return all(k[-1] == "NA" for k in key)


def make_map(anchors: list[tuple[int, float]], clock: str, guess: float | None = None):
    """Якорі однієї епохи → (функція секунди→UTC або None, назва мапи, примітка, межі якорів)."""
    pts = sorted(set(anchors), key=lambda a: a[1])
    if not pts:
        return None, "none", "", None
    first, last = pts[0], pts[-1]
    span = last[1] - first[1]
    if span >= MIN_LINEAR_SPAN_S and last[0] != first[0]:
        nodes = [first]                        # вузли ламаної — рознесені ≥ 6 год; крайні якорі — завжди
        for a in pts[1:-1]:
            if min(a[1] - nodes[-1][1], last[1] - a[1]) >= MIN_LINEAR_SPAN_S:
                nodes.append(a)
        nodes.append(last)
        lo, hi = RATE_BOUNDS[clock]
        rates = [(nodes[n][0] - nodes[n - 1][0]) / (nodes[n][1] - nodes[n - 1][1]) - 1.0
                 for n in range(1, len(nodes))]
        for rate in rates:
            if not lo <= rate <= hi:
                return None, "none-rate", (f" (швидкість {rate * 100:+.3f} % поза межами {clock} — якорі "
                                           f"суперечать, найімовірніше чужа епоха"
                                           + ("; кварц, що часом стояв, дає те саме — тоді map --clock lsi)" if clock == "lse"
                                              else ")")), None
        k = span / (last[0] - first[0])
        bend = max(abs(first[1] + (d - first[0]) * k - u) for d, u in nodes)
        note = (f", годинник пристрою {((last[0] - first[0]) / span - 1.0) * 100:+.4f} % проти хоста (вузлів "
                f"{len(nodes)} за {span / 3600:.2f} год; швидкість між сусідніми {min(rates) * 100:+.4f}…"
                f"{max(rates) * 100:+.4f} %; ±1 с на якорі; найбільше відхилення вузла від прямої {bend:.0f} с)")

        def utc(s: int) -> float:
            n = 0
            while n < len(nodes) - 2 and s > nodes[n + 1][0]:
                n += 1
            a, b = nodes[n], nodes[n + 1]
            return a[1] + (s - a[0]) * (b[1] - a[1]) / (b[0] - a[0])

        return utc, "linear" if len(nodes) == 2 else "piecewise", note, (first[0], last[0])
    if clock == "lse":
        d0, u0 = last
        return (lambda s: u0 + (s - d0)), "offset", "", None
    if guess is not None:                      # `judge`: край паспортної смуги LSI замість невідомої швидкості
        d0, u0 = last
        return (lambda s: u0 + (s - d0) / (1.0 + guess)), "guess", "", None
    return None, "none-lsi", " (LSI: без другого якоря, рознесеного на ≥ 6 год, швидкість невідома)", None


def find_pair(key: list[tuple], records: list[dict]) -> list[int]:
    """Де в записах стоїть ключова пара (сусідні виміри однієї епохи) → індекси її другого виміру."""
    hits, base = [], 0
    for ep in split_epochs(records):
        meas = [(base + i, meas_key(r)) for i, r in enumerate(ep) if r["kind"] == "meas"]
        hits += [meas[i + 1][0] for i in range(len(meas) - 1) if [meas[i][1], meas[i + 1][1]] == key]
        base += len(ep)
    return hits


def n_meas(records: list[dict]) -> int:
    return sum(1 for r in records if r["kind"] == "meas")


def common(old: list[dict], new: list[dict]) -> list[tuple[int, int]]:
    """Спільні виміри двох дампів → [(індекс у old, індекс у new)], обидва зростають. Тотожність —
    `meas_key` (seq сторінки, секунда, показ, температура), що трапляється в кожному дампі рівно раз."""
    def index(records: list[dict]) -> dict[tuple, int]:
        at: dict[tuple, int] = {}
        for i, r in enumerate(records):
            if r["kind"] == "meas":
                at[meas_key(r)] = -1 if meas_key(r) in at else i
        return at

    b = index(new)
    out: list[tuple[int, int]] = []
    for key, i in index(old).items():
        k = b.get(key, -1)
        if i >= 0 and k >= 0 and (not out or (i > out[-1][0] and k > out[-1][1])):
            out.append((i, k))
    return out


def one_board(old: list[dict], new: list[dict], at: list[tuple[int, int]], later: bool) -> bool:
    """Спільні виміри — один журнал чи збіг двох плат: удома шток обох стоїть на упорі за тієї самої кімнатної температури, і перші
    мітки після ввімкнення бувають ті самі. Цілий дамп, знятий пізніше (later), несе все, що ряд мав від першого спільного виміру;
    раніший чи битий — сам лежить у ряді. Половина — запас на нечитабельні dw і биті рядки."""
    def held(a: list[dict], b: list[dict]) -> bool:
        keys = {meas_key(r)[1:] for r in b if r["kind"] == "meas"}      # без сторінки: її номер битий дамп міг загубити
        own = [meas_key(r)[1:] in keys for r in a if r["kind"] == "meas"]
        return 2 * sum(own) >= len(own)

    i, k = at[0]
    return held(old[i:], new) or (not later and held(new[k:], old))


def union(a: list[dict], b: list[dict], after_s: int | None) -> list[dict]:
    """Проміжок між спільними вимірами: записи обох дампів без повторів (один міг дістати `#X` чи загубити
    рядок там, де другий цілий). За часом — лише коли проміжок у межах однієї епохи; інакше — `a`, тоді `b`."""
    in_a, in_b = ({meas_key(r) for r in x if r["kind"] == "meas"} for x in (a, b))
    if in_a <= in_b:
        return b
    if in_b <= in_a:                       # якір епохи без виміру (перший ще в RAM) не губимо
        return a + [r for r in b if r["kind"] == "anchor" and r not in a]
    extra = [r for r in a if r["kind"] == "meas" and meas_key(r) not in in_b]
    one = not any(r["kind"] == "anchor" for r in a + b)
    for side in (a, b):
        sec = ([] if after_s is None else [after_s]) + [r["s"] for r in side if r["kind"] == "meas"]
        one = one and all(sec[n] > sec[n - 1] for n in range(1, len(sec)))
    if not one:
        return extra + b
    return [r for r in b if "s" not in r] + sorted([r for r in b if "s" in r] + extra, key=lambda r: r["s"])


def merge(old: list[dict], new: list[dict], at: list[tuple[int, int]]) -> list[dict]:
    """Два дампи з шовом → один ряд: спільні виміри, між ними й після останнього — `union`."""
    out: list[dict] = []
    i0 = k0 = 0
    after = None
    for i, k in at:
        out += [*union(old[i0:i], new[k0:k], after), new[k]]
        i0, k0, after = i + 1, k + 1, new[k]["s"]
    return out + union(old[i0:], new[k0:], after)


def stitch(parsed: list[dict], report: list[str]) -> list[dict]:
    """Дампи візитів → ряди без повторів: кільце старе затирає, тож виміри, яких в останньому дампі
    вже немає, беруть із попередніх файлів. Немає спільного виміру — ряд порвано вголос."""
    # У битому дампі міг загубитись рядок `#P`, і тоді виміри носять номер попередньої сторінки. Номер беремо з цілого дампа, де
    # ті самі виміри є (повтор візиту, наступний візит), — інакше вони ляжуть у ряд удруге. Номера, який цілий дамп підтверджує, не
    # чіпаємо: такий самий вимір буває й в іншій епосі.
    whole = [r for t in parsed if dump_whole(t["dump"]) for r in t["dump"]["records"] if r["kind"] == "meas"]
    sure, page = {meas_key(r) for r in whole}, {meas_key(r)[1:]: r["pg"] for r in whole}
    for r in (r for t in parsed if not dump_whole(t["dump"]) for r in t["dump"]["records"] if r["kind"] == "meas"):
        if meas_key(r) not in sure:
            r["pg"] = page.get(meas_key(r)[1:], r["pg"])

    def last(g: dict) -> float:
        return max((parsed[n]["anchors"][0][1] for n in g["files"] if parsed[n]["anchors"]), default=0.0)

    groups: list[dict] = []
    for n, t in enumerate(parsed):
        records = t["dump"]["records"]
        if n < len(parsed) - 1:
            why = install_key(t["dump"])[1]
            if why:
                report.append(f"файл {n + 1}: {why} — не доведено, що живлення не зникало; якір не призначено"
                              + (", виміри взято" if n_meas(records) else ""))
            if not n_meas(records):
                continue
        g = groups[-1] if groups else None
        if g and not records:
            report.append(f"файл {n + 1}: дампа немає — не використано")
            continue
        taken = t["anchors"][0][1] if t["anchors"] and dump_whole(t["dump"]) else 0.0
        same = [(x, p) for x in groups if (p := common(x["records"], records)) and one_board(x["records"], records, p, taken > last(x))]
        g, at = max(same, key=lambda f: len(f[1]), default=(g, []))
        if g and at:
            if g is not groups[-1]:
                g["mixed"] = True
                report.append(f"файл {n + 1}: плата та сама, що у файлі {g['files'][-1] + 1}, а між ними — файли іншої; першою на "
                              f"дереві вважаю ту, чий останній візит раніший; якщо плату знімали й повернули, це хибно — судити "
                              f"відрізками (--plan, п. 3 є)")
            newer = (any(r["kind"] in ("meas", "anchor") for r in records[at[-1][1] + 1:])
                     or n_meas(g["records"][at[-1][0] + 1:]) == 0)
            g["records"] = merge(g["records"], records, at)
            if newer:
                g["files"].append(n)
            else:          # порядок файлів або обрізаний дамп: рядок стану не кінець ряду
                report.append(f"файл {n + 1}: нового після попереднього не несе — порядок файлів чи обрізаний дамп")
                g["files"].insert(-1, n)
            continue
        if g and n_meas(records) and {meas_key(r) for r in g["records"] if r["kind"] == "meas"} <= {
                meas_key(r) for r in records if r["kind"] == "meas"}:
            report.append(f"файл {g['files'][-1] + 1}: його виміри стоять у дампі файла {n + 1} більш ніж раз — "
                          f"неоднозначно, якір не призначено")
            groups.pop()
        elif g:
            report.append(f"файл {n + 1}: попереднього не продовжує — РЯД ПОРВАНО: кільце затерло спільне (візити рідші за "
                          f"місткість журналу), журнал стерто або це інша плата; далі — окремі епохи")
        groups.append({"records": list(records), "files": [n]})
    # запасну готують удома, поки на дереві стоїть перша, тож файли двох плат у часі перемішані: ряди — за останнім візитом
    return sorted(groups, key=last)


def clock_clash(texts: list[str], named: str | None) -> str:
    """--clock проти поля `#S`, яке каже сама плата: що суперечить, або ''. Чи це відмова, вирішує режим."""
    for n, t in enumerate(texts, 1):
        said = parse_capture(t)["clock"]
        if named and said and said != named:
            return f"--clock {named}, а рядок `#S` файла {n} каже {said}"
    return ""


def map_captures(texts: list[str], clock: str | None = None) -> tuple[list[dict], list[str], bool]:
    """Тексти захоплень у порядку часу → (рядки CSV з усіх візитів, звіт, чи останній дамп
    цілий і ряд без розриву)."""
    b = build(texts, clock)
    return b["rows"], b["report"], b["whole"]


def build(texts: list[str], clock: str | None, guess: float | None = None) -> dict:
    """Зшитий і відображений ряд: rows · report · whole · epochs (по епосі: вимірів, UTC якорів, мапа, джерело; seam — чи
    стоїть перед нею розрив ряду: UTC, до якого попередній ряд доведено цілим дампом, −inf — нічим; reborn — UTC, коли після
    останнього її запису календар почався знову, або None) · visits (UTC візитів, чий дамп цілий, а якорі згодні) · boots
    (якорі BOOT: епоха, код скиду, UTC або None) · mixed (файли двох плат у часі перемішані)."""
    parsed = [parse_capture(t) for t in texts]
    report: list[str] = []
    for n, t in enumerate(parsed):
        a = t["anchors"]
        if len(a) >= 2 and abs((a[1][0] - a[0][0]) - (a[1][1] - a[0][1])) > ANCHOR_AGREE_S:
            report.append(f"файл {n + 1}: якорі одного захоплення розходяться понад {ANCHOR_AGREE_S:.0f} с — "
                          f"файл без якоря")
            t["anchors"] = []
    dump = parsed[-1]["dump"]
    whole = dump_whole(dump)
    if dump["end"] is None:
        report.append("дамп зчитування без `#E` — обрізаний: решти рядків у файлі немає")
    elif not whole:
        report.append(f"дамп: `#E`={dump['end']}, розібрано {len(dump['records'])}, битих {dump['bad']} — "
                      f"рядки загублені чи биті")
    elif missed := missed_pages(dump["records"]):
        report.append(f"сторінок кільця журнал обійшов: {missed} (номер `#P` стрибає — мертва комірка чи стирання): кільце коротше на "
                      f"≈ {10.6 * missed:.1f} доби з ≈ 180, а вимірів це не коштує; якщо там само перерва в часі — сторінка не читається")
    rows: list[dict] = []
    corrupt = garbage = 0
    infos: list[dict] = []
    boots: list[tuple[int, int, float | None]] = []
    seen_at = {n: t["anchors"][0][1] for n, t in enumerate(parsed) if t["anchors"] and dump_whole(t["dump"])}
    till = float("-inf")                           # до цієї миті ряди доведено цілими дампами
    groups = stitch(parsed, report)
    for g in groups:
        epochs = split_epochs(g["records"]) or [[]]
        e0, r0 = len(infos), len(rows)
        reborn = _map_group([parsed[n] for n in g["files"]], g["files"], epochs, clock, guess, rows, report, infos, boots)
        infos[-1]["reborn"] = reborn
        if e0:
            first = e0
            # Домашнє буває лише в іншої плати, і журнал її починається зі сторінки 0. Не з неї — кільце вже оберталось: найпевніше це та
            # сама плата, чиє спільне воно затерло, і все, що в ньому є, — з дерева
            if next((r["pg"] for r in g["records"] if r["kind"] == "meas"), None) == 0:
                first = _off_tree(rows, r0, infos, e0, till, report)
                boots = [x for x in boots if x[0] < e0 or (x[0] >= first and (x[2] is None or x[2] > till))]
            for k in range(e0, min(first, len(infos) - 1) + 1):
                infos[k]["seam"] = till
        till = max([till, *(seen_at[n] for n in g["files"] if n in seen_at)])
        seen = sum(1 for r in g["records"] if r["kind"] == "corrupt")
        corrupt += seen
        garbage += sum(1 for e in epochs for r in e if r["kind"] == "corrupt") - seen
    if corrupt:
        report.append(f"рядків #X (dw порвано чи ліг не тим): {corrupt}")
    if garbage:
        report.append(f"вимірів зі сміттєвого dw без #X (час потім вернувся назад): {garbage} — відкинуто")
    return {"rows": rows, "report": report, "whole": whole and len(groups) == 1, "epochs": infos,
            "visits": list(seen_at.values()), "boots": boots, "mixed": any("mixed" in g for g in groups)}


def _off_tree(rows: list[dict], r0: int, infos: list[dict], e0: int, till: float, report: list[str]) -> int:
    """Ряд після розриву (рядки від r0, епохи від e0). До миті till на дереві стояла попередня плата, тож усе, що ця писала
    раніше, — домашнє: викидає такі рядки й епохи без UTC перед першою, що має після till вимір чи якір (на LSI з одним якорем
    UTC немає, але дерево епоха бачила). → номер тієї першої."""
    dated = [(r["epoch"], int(r["utc_unix"])) for r in rows[r0:] if r["utc_unix"] != "NA"]
    if till < 0 or not dated:
        return e0
    seen = dated + [(k, u) for k in range(e0, len(infos)) for u in infos[k]["anchors"]]
    first = min((k for k, u in seen if u > till), default=dated[-1][0] + 1)
    keep = [r for r in rows[r0:] if r["epoch"] >= first and (r["utc_unix"] == "NA" or int(r["utc_unix"]) > till)]
    if len(keep) < len(rows) - r0:
        report.append(f"останній цілий дамп попередньої плати — {dt.datetime.fromtimestamp(till, dt.timezone.utc):%Y-%m-%d}: доти на "
                      f"дереві стояла вона, тож раніші виміри цієї — домашні, відкинуто {len(rows) - r0 - len(keep)}")
        rows[r0:] = keep
    for k in range(e0, first):
        infos[k].update(n=0, anchors=[], kind="home")
    return first


def _map_group(caps: list[dict], names: list[int], epochs: list[list[dict]], clock: str | None, guess: float | None,
               rows: list[dict], report: list[str], infos: list[dict], boots: list[tuple[int, int, float | None]]) -> float | None:
    """Один зшитий ряд: якорі файлів → епохи → рядки з UTC (дописує в rows, report, infos, boots).
    → коли календар почався знову після останнього запису (UTC), або None."""
    base, reborn = len(infos), None
    per_epoch: list[list[tuple[int, float]]] = [[] for _ in epochs]
    said: list[set[str]] = [set() for _ in epochs]         # джерело годинника — за `#S` якорів епохи; мовчазні не рахуються
    last = epochs[-1]
    last_rec_s = max((r["s"] for r in last if r["kind"] in ("meas", "anchor")), default=None)
    for a in caps[-1]["anchors"][:1]:      # один якір на файл
        if not dump_whole(caps[-1]["dump"]):   # обрізаний дамп міг не дійти до епохи, якій якір належить
            report.append("дамп зчитування неповний — якір зчитування не призначено (повтори захоплення)")
        elif last_rec_s is None or a[0] >= last_rec_s - cad_s(last) // 4:
            per_epoch[-1].append(a)
            said[-1] |= {caps[-1]["clock"]} - {None}
        else:
            report.append(f"якір зчитування {a[0]} < останнього запису {last_rec_s}: календар скинувся "
                          f"після журналу — якір не належить жодній епосі дампа")
            reborn = a[1] - (a[0] - CAL0)

    for i, t in enumerate(caps[:-1]):
        n = names[i]
        if not t["anchors"]:
            continue
        a = t["anchors"][0]
        key, _ = install_key(t["dump"])
        if key is None:                         # причину вже надрукував `stitch`
            continue
        hits = [k for k, ep in enumerate(epochs) if find_pair(key, ep)]
        if len(hits) != 1:
            report.append(f"файл {n + 1}: ключова пара знайдена в {len(hits)} епохах ряду — якір не призначено")
        elif a[0] < key[-1][1] - cad_s(epochs[hits[0]]) // 4:
            report.append(f"файл {n + 1}: якір {a[0]} раніший за власну ключову пару — календар скинувся між "
                          f"ними; не призначено")
        else:
            per_epoch[hits[0]].append(a)
            said[hits[0]] |= {t["clock"]} - {None}

    for k, ep in enumerate(epochs):
        anc = per_epoch[k]
        if {"lsi", "lse"} <= said[k]:           # джерело міняє лише скид календаря, тобто нова епоха
            report.append(f"епоха {base + k}: захоплення називають різні джерела годинника — якорі не однієї епохи, не призначено")
            anc = []
        src = said[k].pop() if len(said[k]) == 1 else None
        ck = clock or src or "lsi"                 # чиї межі швидкості ставлять мапу
        if src == "lse" and make_map(anc, "lse")[1] == "offset":
            ck = "lse"                             # один якір кварцу швидкості не має, тож --clock lsi їй нічого не лікує — лише забрав би UTC
        mark = f"@{ck}" if src and ck != src else ""       # межі назвав --clock поверх поля `#S`
        if anc and not (clock or src):
            report.append(f"епоха {base + k}: джерела годинника не каже жоден рядок `#S` — взято LSI; якщо це кварц — --clock lse")
        f, kind, note, bounds = make_map(anc, ck, guess)
        meas = [r for r in ep if r["kind"] == "meas"]
        report.append(f"епоха {base + k}: вимірів {len(meas)}, якорів {len(anc)}, мапа {kind}{mark}{note}")
        infos.append({"n": len(meas), "anchors": [u for _, u in anc], "kind": kind, "seam": False, "reborn": None, "clock": ck})
        cad, press = next((r["cad"] for r in ep if r.get("cad")), DEFAULT_CAD_MIN), 0
        for r in ep:
            cad = r.get("cad") or cad              # каденс може змінитись посеред епохи (перепрошивка)
            if r["kind"] == "anchor" and r["reason"] == REASON_BOOT:
                boots.append((base + k, r["code"], f(r["s"]) if f is not None else None))
                press += r["code"] == RESET_PIN
            if r["kind"] != "meas":
                continue
            how = kind
            if f is not None:
                utc = f(r["s"])
                if bounds and not bounds[0] <= r["s"] <= bounds[1]:
                    how = kind + "-extrap"
                how += mark
            elif r["tv"]:
                utc, how = float(r["s"]), "device-utc"
            else:
                utc = None
            rows.append({
                "utc_unix": "NA" if utc is None else f"{utc:.0f}",
                "utc_iso": "NA" if utc is None else
                dt.datetime.fromtimestamp(round(utc), dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
                "board_s": r["s"], "epoch": base + k, "map": how,
                "reading": r["reading"], "temp_c": r["temp"], "cad_s": 60 * cad, "clock": src or ck, "leg": (base + k, press),
            })
    return reborn


def write_csv(fh, rows: list[dict]) -> None:
    w = csv.DictWriter(fh, fieldnames=FIELDS, extrasaction="ignore")
    w.writeheader()
    w.writerows(rows)


def leaps(seq: list[tuple], limit: int, when) -> tuple[str, str]:
    """«Показ (не) стрибає» → (що видно; що робити — або порожньо). seq — (відтинок, секунда пристрою, показ, каденс у секундах) у
    порядку журналу; відтинок — від кнопки до кнопки в одній епосі. when(n) — коли стався вимір n. Крок через кнопку й перший
    після неї не лічаться: там рами торкаються руки. NA й пропущена мітка кроку не дають."""
    size = {}
    for n in range(2, len(seq)):
        (k0, *_), (k1, s0, a, _), (k2, s1, b, cad) = seq[n - 2:n + 1]
        if k0 == k1 == k2 and "NA" not in (a, b) and s1 - s0 <= 1.5 * cad:
            size[n] = abs(int(b) - int(a))
    far = [n for n, d in size.items() if d > limit]
    if not far and len(size) < JUMP_FEW:
        return f"чи стрибає показ, судити рано: кроків {len(size)}, а треба від {JUMP_FEW}", ""
    usual = f"звичайний {median(size.values()):.0f} (у сосен 7–38), найбільший {max(size.values())}, межа {limit} відліків"
    if not far:
        return f"показ не стрибає: кроків {len(size)}, {usual}", ""
    if len(far) < JUMP_MANY:
        return (f"показ стрибнув, разів — {len(far)}, уперше {when(far[0])}: кроків {len(size)}, {usual}",
                "дотик, мороз чи зсув рами: оглянути й записати")
    return (f"показ СТРИБАЄ: {len(far)} із {len(size)} кроків, уперше {when(far[0])}, востаннє {when(far[-1])}; {usual}",
            "стовбур так майже не ходить: найперше дріт датчика (--plan, п. 3 д); день записати, і доки причини не знайдено, ряду від "
            "нього не вірити")


def since_button(records: list[dict], limit: int) -> str:
    """Той самий рядок для `capture` — лише від попередньої кнопки: до неї датчик рухали руками. Її давність видає мокрий порт."""
    def ago(s: float) -> str:
        return f"{s / 86400:.1f} доби тому" if s >= 86400 else f"{s / 3600:.1f} год тому"

    own = split_epochs(records)[-1]
    k = max((n for n, r in enumerate(own) if r["kind"] == "anchor" and (r["reason"], r["code"]) == (REASON_BOOT, RESET_PIN)), default=-1)
    seq = [(0, r["s"], r["reading"], cad_s(own)) for r in own[max(k, 0):] if r["kind"] == "meas"]
    said, do = leaps(seq, limit, lambda n: f"≈ {ago(seq[-1][1] - seq[n][1])}")
    since, more = "від початку запису", f". Датчик ще не на дереві — це норма, далі не читати. На дереві — {do}" if do else ""
    if k >= 0:
        since = f"від попередньої кнопки, {ago(max(r['s'] for r in own[k:] if 's' in r) - own[k]['s'])},"
        more = more or ("; якщо тоді її ніхто не тиснув, намок порт, і весь ряд судить judge" if len(seq) < JUMP_FEW + 2 else "")
    return f"{since} {said}{more}"


# ── межі присуду ─────────────────────────────────────────────────────────────

def on_tree(rows: list[dict], mounted: float) -> int:
    """Епоха живлення, що пережила монтаж, — перша на дереві; −1 — журнал починається вже після нього. Каденс запасу: --mounted
    дають до хвилини, а новий елемент пише перший вимір уже за кілька секунд, і без запасу «змонтованою» лишалась би епоха,
    яку він обірвав."""
    return max((r["epoch"] for r in rows if r["utc_unix"] != "NA" and int(r["utc_unix"]) <= mounted + 60 * DEFAULT_CAD_MIN), default=-1)


def squeeze(b: dict, where: str, anew: bool) -> dict | None:
    """Епохи без UTC → копія b, де вони мають місце: між сусідніми епохами з UTC, а після останньої — до миті, коли календар
    почався знову (`reborn`). Тривалість епохи відома з її секунд, а темрява в сумі — це проміжок хоста мінус тривалості; бути
    вона могла лише там, де календар почався з CAL0, а як ділиться між такими місцями — невідомо. where: `early` — вся після
    епох, `late` — вся перед ними, `even` — порівну. Секунди, що йдуть далі за попередню епоху, — просідання: календар уцілів. За
    молодої попередньої (YOUNG_S) так само виглядає й новий календар: якір BOOT і перша пара чекають у RAM каденсу без скиду
    (logger_journal.h), і в петлі скидів він її переростає. anew — друге прочитання: такі календарі нові, скільки їх вмістить
    темрява. None — затиснути нема чим або числа не сходяться."""
    rows = [dict(r) for r in b["rows"]]
    infos = [dict(e) for e in b["epochs"]]
    by: dict[int, list[dict]] = {}
    for r in rows:
        by.setdefault(r["epoch"], []).append(r)
    order = sorted(by)
    dated = [k for k in order if by[k][0]["utc_unix"] != "NA"]

    def pace(k: int) -> float | None:
        a, z = by[k][0], by[k][-1]
        dev = z["board_s"] - a["board_s"]
        return (int(z["utc_unix"]) - int(a["utc_unix"])) / dev if dev > 0 else None

    for n, left in enumerate(dated):
        right = dated[n + 1] if n + 1 < len(dated) else None
        mid = [k for k in order if k > left and (right is None or k < right)]
        if not mid:
            continue
        born = infos[mid[-1]]["reborn"]
        chain = [left, *mid] if born is not None else [left, *mid, right]
        if chain[-1] is None or any(infos[k]["seam"] for k in range(left + 1, chain[-1] + 1)):
            return None                            # праворуч краю немає або розрив ряду: чи все між ними збереглось, невідомо
        zero_s = {}                                # секунда календаря, від якої лічити епоху
        for i in range(1, len(chain)):
            k, s = chain[i], by[chain[i - 1]][-1]["board_s"]
            zero_s[k] = s if by[k][0]["board_s"] > s else CAL0
        if any(by[k][0]["board_s"] < s for k, s in zero_s.items()):
            return None                            # календар не від нуля — тривалості з секунд не видно
        known = [x for x in (pace(left), pace(right) if born is None else None) if x]
        rate = sum(known) / len(known) if known else 1.0
        start = int(by[left][-1]["utc_unix"])
        end = born if born is not None else (
            int(by[right][0]["utc_unix"]) - (by[right][0]["board_s"] - zero_s[right]) * (pace(right) or rate))
        dark = end - start - sum(by[k][-1]["board_s"] - zero_s[k] for k in mid) * rate
        if dark < -(LSI_WANDER * (end - start) + 2 * by[left][-1]["cad_s"]):
            return None
        for k in chain[1:] if anew else ():        # молоду епоху переріс новий календар
            if CAL0 < zero_s[k] < CAL0 + YOUNG_S and (zero_s[k] - CAL0) * rate <= dark:
                dark, zero_s[k] = dark - (zero_s[k] - CAL0) * rate, CAL0
        at = [i for i, k in enumerate(chain[1:]) if zero_s[k] == CAL0]      # i — «перед i-ю», len(mid) — «після всіх»
        at = [*at, len(mid)] if born is not None else at or [len(mid)]
        at = {"early": at[-1:], "late": at[:1], "even": at}[where]
        zero = float(start)
        for i, k in enumerate(mid):
            zero += max(dark, 0.0) / len(at) * (i in at)
            for r in by[k]:
                r["utc_unix"], r["map"] = f"{zero + (r['board_s'] - zero_s[k]) * rate:.0f}", "squeezed"
            infos[k]["anchors"] = [zero]
            zero += (by[k][-1]["board_s"] - zero_s[k]) * rate
    return {**b, "rows": rows, "epochs": infos}


def record(b: dict, mounted: float, until: float) -> dict:
    """Рядок «запис»: виміри вікна, пропуски, перерви → rec (pass · founder · fail). UTC мусять мати всі рядки."""
    end = min(until, max(b["visits"]))
    rows, inside = b["rows"], []
    for r in rows:                                 # порядок журналу = порядок часу
        t = int(r["utc_unix"])
        # порваний ряд може нести той самий вимір двічі, припущена швидкість — насунути епоху на сусідню
        if mounted <= t <= end and not (inside and t < int(inside[-1]["utc_unix"]) + r["cad_s"] / 2):
            inside.append(r)

    def err(r: dict) -> float:
        """Невпевненість UTC рядка: ≈ 1 % ходу LSI на відстань до найближчого якоря його епохи; на кварці — ні."""
        near = min((abs(int(r["utc_unix"]) - u) for u in b["epochs"][r["epoch"]]["anchors"]), default=0.0)
        return LSI_WANDER * near if b["epochs"][r["epoch"]]["clock"] == "lsi" else 0.0

    def pace(r: dict) -> float:
        """Секунд UTC на секунду пристрою в епосі рядка."""
        ep = [x for x in rows if x["epoch"] == r["epoch"]]
        dev = ep[-1]["board_s"] - ep[0]["board_s"]
        return (int(ep[-1]["utc_unix"]) - int(ep[0]["utc_unix"])) / dev if dev > 0 else 1.0

    known = [(r["epoch"], int(r["utc_unix"])) for r in rows]
    home = on_tree(rows, mounted)
    # Пропуски — на сітці ПРИСТРОЮ (секунди журналу): повільний LSI дає менше міток на добу UTC, і лік за
    # UTC карав би справний логер; на краях вікна — темп епохи, між епохами — UTC. Дробом, без округлення
    # кожного проміжку: петля скидів раз на 1.2 каденсу інакше виглядала б цілим рядом.
    missing, tail, gaps = 0.0, end - mounted, []     # перерва: (секунд, від коли, невпевненість, чому це не логер — або '')
    ring = "на розриві ряду: виміри затерло кільце чи міняли плату"

    def torn(a: int, z: int) -> float | None:
        """Розрив ряду між епохами a і z → до якої миті попередній ряд доведено; None — розриву немає."""
        return max((e["seam"] for e in b["epochs"][a + 1:z + 1] if e["seam"]), default=None)

    def quiet(x: dict, since: float, till: float) -> float:
        """Тиша після виміру x, від since до till, куди дістає цілий дамп: дописує перерву, → пропущених міток. Дві не лічаться:
        незакрита пара живе в RAM, і в дампі її немає й у справного логера."""
        if till >= since:
            gaps.append((till - since, since, err(x), ""))
        return max(0.0, (till - since) / (x["cad_s"] * pace(x)) - 2.0)

    for n in range(1, len(inside)):
        x, y = inside[n - 1], inside[n]
        t0, utc = int(x["utc_unix"]), int(y["utc_unix"]) - int(x["utc_unix"])
        same = x["epoch"] == y["epoch"]
        till = torn(x["epoch"], y["epoch"])
        if till is None:
            missing += max(0.0, (y["board_s"] - x["board_s"] if same else utc) / y["cad_s"] - 1.0)
            # у межах епохи перерву міряє сам годинник пристрою — хибить лише його хід за час перерви
            gaps.append((utc, t0, min(err(x) + err(y), LSI_WANDER * utc) if same else err(x) + err(y), ""))
        else:
            missing += quiet(x, t0, till)
            gaps.append((t0 + utc - max(t0, till), max(t0, till), err(x) + err(y), ring))
    if inside:
        first, last = inside[0], inside[-1]
        head, tail = int(first["utc_unix"]) - mounted, end - int(last["utc_unix"])
        till = float("-inf") if home < 0 else torn(home, first["epoch"])      # невідомий початок журналу — це кільце, не логер
        if till is None:
            missing += max(0.0, head / (first["cad_s"] * pace(first)) - 1.0)
            gaps.append((head, mounted, err(first), ""))
        else:
            if till > mounted:                     # плата замовкла ще до монтажу
                missing += quiet([r for r in rows if r["epoch"] <= home][-1], mounted, till)
            gaps.append((head - max(0.0, till - mounted), max(mounted, till), err(first), ring if home >= 0 else
                         "журнал починається вже після --mounted: початок затерло кільце, або це день отворів, а не датчика"))
        missing += quiet(last, int(last["utc_unix"]), end)
    else:
        gaps.append((tail, mounted, 0.0, ""))
    share = len(inside) / (len(inside) + missing) if inside else 0.0
    day, final = 86400.0, end >= until
    # перерва понад межу — вирок одразу; частка до кінця вікна ще може вирівнятись
    over = [g for g in gaps if g[0] - g[2] > GAP_FAIL_D * day and not g[3]]
    if over or (final and share < REC_FAIL):
        rec = "fail"
    elif share >= REC_PASS and all(g + e <= GAP_PASS_D * day for g, _, e, _ in gaps):
        rec = "pass"
    else:
        rec = "founder"
    # епохи живлення у вікні: після тієї, що пережила монтаж; порожня остання — теж (BOOT ліг, виміру ще немає)
    start = dict(reversed(known))
    alive = bool(known) and known[-1][1] >= end      # журнал пережив кінець вікна — що було далі, не судимо
    resets = sum(1 for k in range(max(home, 0) + 1, len(b["epochs"])) if not b["epochs"][k]["seam"]
                 and (start[k] <= end if k in start else not alive)) + (b["epochs"][-1]["reborn"] is not None and not alive)
    return {"rec": rec, "inside": inside, "missing": missing, "share": share, "gap": max(over or gaps), "end": end,
            "final": final, "resets": resets, "torn": any(e["seam"] for e in b["epochs"]),
            "stopped": not inside or tail > 3 * inside[-1]["cad_s"] + err(inside[-1])}


def judge(texts: list[str], mounted: float, until: float, clock: str | None, jump: int = JUMP) -> tuple[list[str], str]:
    """Захоплення всіх візитів + UTC монтажу → (рядки звіту, підсумок: pass · fail · founder · interim · na).
    Рахує лише те, що видно з файлів; де доказу немає — каже, чого бракує."""
    def day(t: float) -> str:
        return dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime("%Y-%m-%d")

    def home(b: dict) -> int:
        return max(on_tree(b["rows"], mounted), 0)

    def usable(b: dict) -> bool:
        """Викидає виміри без UTC, зняті певно ДО монтажу; → чи решта вся з UTC."""
        done = home(b)
        b["rows"] = [r for r in b["rows"] if r["utc_unix"] != "NA" or r["epoch"] >= done]
        return bool(b["rows"]) and all(r["utc_unix"] != "NA" for r in b["rows"])

    b = build(texts, clock)
    out = [f"— {m}" for m in b["report"]]
    tree = b["epochs"][home(b):]                   # від монтажу
    off = any(e["kind"] == "none-rate" and e["clock"] == "lse" for e in tree)
    ran = {e["clock"] for e in tree if e["anchors"]}       # від чого йшов годинник на дереві
    if off:                                        # запис судимо й тоді — у смузі LSI
        clock_line = ("швидкість поза межами кварцу (±200 ppm): чужа епоха — або кварц часом стояв, тоді map --clock lsi і суд "
                      "11_tomst_rhythm.py; вирішує founder")
        clock = "lsi"
        b = build(texts, clock)
    elif ran == {"lse"}:
        clock_line = "судить 11_tomst_rhythm.py --mounted <дата> (CSV режиму map + файли TOMST)"
    elif "lse" in ran:
        clock_line = "кварц став посеред ряду, далі годинник ішов від LSI — вирішує founder"
    else:
        clock_line = "годинник ішов від LSI — не судимо (присуд — лише кварц)"

    def placed(x: dict) -> list[dict]:
        """Збірка як є, а з епохами без якоря — усі її прочитання; [] — UTC решти не дістати."""
        if usable(x):
            return [x]
        reads = [squeeze(x, w, anew) for anew in (False, True) for w in ("early", "even", "late")]
        return reads if all(y and usable(y) for y in reads) else []

    tries, swept = placed(b), False
    if not tries:                                  # епоха LSI з одним якорем: уся паспортна смуга, крок 1 % — як LSI_WANDER у err().
        lo, hi = RATE_BOUNDS["lsi"]                # Швидкість, за якої темрява відʼємна, неможлива; решта мусить сказати те саме
        tries = [x for n in range(15) for x in placed(build(texts, clock, lo + (hi - lo) * n / 14))]
        swept = bool(tries)
    early = not b["visits"] or max(b["visits"]) < mounted + 3 * 60 * DEFAULT_CAD_MIN
    if early or not tries:
        out += ["запис: НЕ ОБЧИСЛЕНО — " + ("немає цілого захоплення після монтажу" if early else
                                            "немає вимірів або їхнього UTC (причина — рядки епох вище)"),
                "ЛОГЕР: не обчислено"]
        return out, "na"
    res = [record(x, mounted, until) for x in tries]
    top = max(range(len(res)), key=lambda n: res[n]["gap"][0])       # звіт — за найдовшою перервою з прочитань
    r, x = res[top], tries[top]
    rec = r["rec"] if len({x["rec"] for x in res}) == 1 else "founder"
    if b["mixed"] and rec == "pass":               # тишу однієї плати могли закрити домашні рядки іншої
        rec = "founder"
    resets = max(x["resets"] for x in res)
    squeezed = any(x["map"] == "squeezed" for x in tries[0]["rows"])
    inside, final = r["inside"], r["final"]
    if not b["whole"] and not final and not r["torn"]:
        out.append(f"останній файл неповний — суджу до {day(r['end'])}; повтори захоплення")

    def span(values: list[float], unit: str, digits: int = 1) -> str:
        lo, hi = min(values), max(values)
        return f"{lo:.{digits}f}{unit}" if f"{lo:.{digits}f}" == f"{hi:.{digits}f}" else f"{lo:.{digits}f}…{hi:.{digits}f}{unit}"

    word = {"pass": "пройшов", "fail": "ПРОВАЛ", "founder": "між межами або не доведено — вирішує founder"}
    out.append(f"вікно {day(mounted)} … {day(r['end'])}: вимірів {len(inside)}, пропущено "
               f"{span([x['missing'] for x in res], '', 0)}")
    out.append(f"запис: {span([x['share'] * 100 for x in res], ' %')}, найдовша перерва "
               f"{span([x['gap'][0] / 86400 for x in res], ' доби')} від {day(r['gap'][1])}"
               + (f" (± {r['gap'][2] / 86400:.1f} — хід LSI)" if r["gap"][2] > 4320 else "")
               + (f" — {r['gap'][3]}; логера за це не судимо" if r["gap"][3] else "")
               + (" — швидкість годинника однієї епохи невідома, пораховано по всій смузі LSI" if swept else "")
               + (" — є епоха живлення без якоря: темряви відомо скільки, не відомо де, тож пораховано для крайніх місць і "
                  "рівного поділу" if squeezed else "")
               + f" — {word[rec]}")
    human = resets or r["stopped"] or r["torn"]
    if human:
        why = [w for w, on in ((f"живлення чи календар скидались: {resets}", resets),
                               (f"ряд став {day(int(inside[-1]['utc_unix'])) if inside else 'до монтажу'}", r["stopped"]),
                               ("ряд порвано", r["torn"])) if on]
        out.append(f"елемент: {' · '.join(why)} — журнал не відрізняє сілий елемент від провалу напруги чи зависання; "
                   f"судить запис візиту (напруга, чи міняли): сів — ПРОВАЛ")
    else:
        out.append("елемент: живлення не зникало " + ("до кінця вікна — дожив" if final else
                   f"— живий на {day(r['end'])}") + " (звір із записами візитів, чи не міняли)")
    out.append(f"годинник: {clock_line}")
    na = sum(1 for x in inside if x["reading"] == "NA")
    edge = sum(1 for x in inside if x["reading"] != "NA" and not TRACK_EDGE[0] <= int(x["reading"]) <= TRACK_EDGE[1])
    out.append(f"окремо, логера не валить — датчик і дріт: без показу {na} із {len(inside)}"
               + (f", на упорі доріжки {edge} (обрив землі датчика чи шток поза ходом)" if edge else "")
               + " · рама й стрижень: лише огляд візиту")
    said, do = leaps([(x["leg"], x["board_s"], x["reading"], x["cad_s"]) for x in inside], jump,
                     lambda n: day(int(inside[n]["utc_unix"])))
    out.append(f"окремо — {said}" + (f" — {do}" if do else "")
               + " · тихого обриву звідси не видно: добовий розмах проти TOMST — --plan, п. 5")
    seen = [c for k, c, u in x["boots"] if k >= home(x) and (u is None or mounted <= u <= r["end"])]      # вдома скидали руками
    kinds = " · ".join(f"{RESET_NAMES.get(c, f'код {c}')} {seen.count(c)}" for c in sorted(set(seen)))
    out.append(f"окремо — скиди у вікні: {kinds or 'немає'} (візит — одна-дві «кнопки»; петлі скидів, коротшої за каденс, "
               f"видно лише останній)" + (" — ⚠️ логер зависав: шукати причину, доки сезон іде" if 4 in seen or 6 in seen else ""))
    temps = [(float(x["temp_c"]), x["cad_s"]) for x in inside if x["temp_c"] != "NA"]
    frost = sum(c for t, c in temps if t < 0) / 3600
    out.append(f"окремо — мороз: {frost:.0f} год нижче 0 °C (температура є в {len(temps)} із {len(inside)})"
               + (" — мороз не суджено" if frost < FROST_MIN_H else ""))
    if rec == "fail":
        end_line, verdict = "ПРОВАЛ за рядком «запис»; що далі — слово founder-а", "fail"
    elif not final:
        end_line, verdict = (f"проміжно — судимо після {day(until)}; забрали дерево чи дозвіл — «відповіді немає», "
                             f"не провал"), "interim"
    elif rec == "founder" or human or off:
        end_line, verdict = "вирішує founder — рядки вище", "founder"
    elif "lse" in ran:
        end_line, verdict = "запис і елемент пройшли; годинник ще не суджено", "na"
    else:
        end_line, verdict = "запис і елемент пройшли", "pass"
    out.append(f"ЛОГЕР: {end_line}")
    return out, verdict


# ── захоплення ────────────────────────────────────────────────────────────────

def capture(ser, fh, wait_s: float, jump: int = JUMP) -> int:
    """Читає консоль від банера до `#E`, пише файл захоплення."""
    print("на візиті TOMST зчитують ПЕРШИМ: без його ряду датчик судити ні з чим\n"
          "натисни RST (на дереві — кнопку на сервісному шнурі) — консоль слухає 5 с після банера")
    deadline = time.time() + wait_s
    buf, sent_d, lines = b"", False, []
    while time.time() < deadline:
        buf += ser.read(256)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            line = raw.decode("ascii", "replace").strip()
            if "#S," in line:
                line = line[line.find("#S,"):]
            if not line:
                continue
            fh.write(line + "\n")
            lines.append(line)
            if line.startswith("#S,"):
                fh.write(f"#H,{time.time():.3f}\n")   # UTC хоста — у мить прийому рядка стану
                fh.flush()
                print(f"— якір: {line}")
                if not sent_d:
                    if line.split(",")[9:] == ["2"]:
                        print("⚠️  кварц не став — годинник іде від LSI, його похибка — відсотки; знову кварц пробують "
                              "лише після зняття живлення")
                    ser.write(b"D\n")
                    sent_d = True
                    deadline = time.time() + wait_s
            elif line.startswith("#E,"):
                ser.write(b"Q\n")
                ser.flush()
                fh.flush()                            # «файл цілий» — лише про те, що диск прийняв
                print(f"— дамп: {line}")
                d = parse_capture("\n".join(lines))["dump"]
                if not dump_whole(d):
                    print("❌ дамп неповний (`#E` ≠ рядків або битий рядок) — повтори захоплення")
                    return 4
                key, why = install_key(d)
                if key is None:
                    print(f"⚠️  як якір встановлення цей файл не годиться: {why} — зачекай і повтори")
                elif temp_missing(key):
                    print("⚠️  температури в останній парі немає — BME280 мовчить (живлення, адреса 0x76/0x77, дріт): "
                          "до монтажу полагодь, без неї не судяться ні мороз, ні годинник")
                meas = [r for r in d["records"] if r["kind"] == "meas"]
                if meas:
                    print(f"— файл цілий: вимірів {len(meas)}, останній показ {meas[-1]['reading']}, температура {meas[-1]['temp']} °C")
                # без «⚠️»: вільний шток теж стоїть на упорі, а за «⚠️» у mount_1.txt аркуш рами велить датчика не вішати
                if meas and meas[-1]["reading"] != "NA" and not TRACK_EDGE[0] <= int(meas[-1]["reading"]) <= TRACK_EDGE[1]:
                    print("— показ на упорі: датчик уже на дереві — щуп відійшов від кори або обірвано дріт, оглянути, не їхати; "
                          "шток ще ні на що не спирається — норма")
                if meas:
                    print(f"— {since_button(d['records'], jump)}")
                print("— сьогодні ж дві копії цього файла й файла TOMST: у теку пілота (не в репозиторій) і листом собі; логера й "
                      "TOMST не стирати, доки не прочитано обидві")
                return 0
            elif line.startswith("ERR") or line == "?":
                print(f"❌ плата відповіла «{line}»")
                return 2
    print("❌ банера чи кінця дампа не дочекались — натисни RST і повтори. Двічі не допомогло: НА ДЕРЕВІ живлення "
          "не знімати — зникне календар епохи; перевір дроти, порт і напругу елемента. НА СТЕНДІ, якщо щойно "
          "стирали сторінки через SWD, — зняти живлення повністю")
    return 3


# ── перевірка логіки ──────────────────────────────────────────────────────────

def selftest() -> int:
    o, u0, day = 946684800, 1764000000, 86400
    pair = f"#P,0,{o + 1800},0,30\n#R,0,1,{o + 1800},0,30\n{o + 1800},0,31000,-1.5\n{o + 3600},0,31004,-1.5\n"

    def cap(dev: int, utc: float, body: str = "", n: int | None = None) -> str:
        """Захоплення: банер + рядок стану `D` (за секунду), тоді дамп."""
        rows = sum(1 for x in body.splitlines() if x and not x.startswith("#E"))
        return (f"\x00#S,{dev},0,1,1,0,9,0,0\n#H,{utc:.1f}\n#S,{dev + 1},0,1,1,0,9,0,0\n#H,{utc + 1.2:.1f}\n"
                + body + (f"#E,{rows if n is None else n}\n" if body or n is not None else ""))

    install = cap(o + 3700, u0, pair)
    after = pair + f"#R,0,2,{o + 5400},0,30\n{o + 5400},0,31010,NA\n{o + 7200},0,NA,NA\n"

    def ru(dev: int) -> float:                     # годинник пристрою йде точно з хостом
        return u0 + dev - (o + 3700)

    # одна епоха: якір встановлення доведено парою свого захоплення → лінія, поза якорями — extrap
    rows, rep, whole = map_captures([install, cap(o + 93700, ru(o + 93700), after)])
    assert whole and [r["map"] for r in rows] == ["linear-extrap", "linear-extrap", "linear", "linear"], (rows, rep)
    assert [r["utc_unix"] for r in rows] == [str(u0 - 1900), str(u0 - 100), str(u0 + 1700), str(u0 + 3500)], rows
    # кільце затерло встановлення, але середній візит тримає шов: один ряд, UTC — крайніми якорями
    def page(q: int, k0: int, n: int) -> str:
        return f"#P,{q},{o + 1800 * k0},0,30\n" + "".join(
            f"{o + 1800 * k},0,{31000 + k},-1.5\n" for k in range(k0, k0 + n))

    p0, p1, p2, p3 = (page(q, 1 + 20 * q, 20) for q in range(4))
    v = [cap(o + 1800 * k + 100, ru(o + 1800 * k + 100), b) for k, b in ((20, p0), (60, p0 + p1 + p2), (80, p2 + p3))]
    rows, rep, whole = map_captures(v)
    assert whole and [int(r["reading"]) for r in rows] == list(range(31001, 31081)), (len(rows), rep)
    assert {r["epoch"] for r in rows} == {0} and rows[79]["utc_unix"] == str(round(ru(o + 1800 * 80))), rep
    assert all(r["utc_unix"] != "NA" for r in rows), rep
    # без середнього візиту спільної пари немає: ряд порвано вголос, а виміри старого файла не гинуть
    rows, rep, whole = map_captures([v[0], v[2]], clock="lse")
    assert not whole and any("РЯД ПОРВАНО" in m for m in rep) and len(rows) == 60 and rows[20]["epoch"] == 1, (len(rows), rep)
    # середній дамп обрізаний або кінчається парою NA: якоря немає, а його виміри — у ряді
    na = p0 + p1 + p2 + f"{o + 1800 * 61},0,NA,NA\n{o + 1800 * 62},0,NA,NA\n"
    late = p2 + f"{o + 1800 * 61},0,NA,NA\n{o + 1800 * 62},0,NA,NA\n" + page(3, 63, 18)
    for mid, end, total in ((v[1].replace("#E,63\n", ""), v[2], 80),
                            (cap(o + 1800 * 62 + 100, ru(o + 1800 * 62 + 100), na),
                             cap(o + 1800 * 80 + 100, ru(o + 1800 * 80 + 100), late), 80)):
        rows, rep, whole = map_captures([v[0], mid, end])
        assert whole and len(rows) == total and len({r["board_s"] for r in rows}) == total, (len(rows), rep)
        assert any("виміри взято" in m for m in rep) and {r["epoch"] for r in rows} == {0}, rep
    # нечитабельний dw (`#X`) саме на шві: виміри беруть зі старішого файла, повторів немає
    torn = (p1 + p2 + p3).replace(f"{o + 1800 * 59},0,31059,-1.5\n{o + 1800 * 60},0,31060,-1.5\n", "#X,00000000000000ff\n")
    rows, rep, whole = map_captures([v[1], cap(o + 1800 * 80 + 100, ru(o + 1800 * 80 + 100), torn)])
    assert whole and [int(r["reading"]) for r in rows] == list(range(31001, 31081)), (len(rows), rep)
    # порваний dw, який кремній видав за справний: слот у майбутньому. Без втрати живлення епоха одна —
    # чи стоїть за ним вимір, чи якір скиду; з кодом POWER_ON — дві: календар справді почався знову
    junk = f"{o + 1800 * 2058},0,40000,21.5\n{o + 1800 * 2059},0,27418,-44.0\n"
    for tail, want in (("", 1), (f"#R,0,2,{o + 1800 * 20 + 60},0,30\n", 1), (f"#R,0,1,{o + 40},0,30\n", 2)):
        recs = parse_capture(cap(o, u0, p0 + junk + tail + p1))["dump"]["records"]
        eps = split_epochs(recs)
        assert len(eps) == want and sum(r["kind"] == "corrupt" for e in eps for r in e) == 2, (want, eps)
    # коротка епоха, а після ввімкнення ще й RST (код не POWER_ON) — справжня втрата живлення, не сміття:
    # останній dw стоїть упритул за попереднім. Злиті епохи дали б ХИБНИЙ UTC, а він гірший за NA
    eps = split_epochs(parse_capture(cap(o, u0, pair + f"#R,0,2,{o + 2400},0,30\n{o + 2400},0,31010,-1.5\n"))["dump"]["records"])
    assert len(eps) == 2 and all(r["kind"] != "corrupt" for e in eps for r in e), eps
    # журнал обійшов мертву сторінку: номер `#P` стрибнув, а час тече — той самий ряд, жодного сміття, і звіт каже, що кільце коротше
    for body, gone in ((p0 + p1, 0), (p0 + p1.replace("#P,1,", "#P,3,"), 2),
                       (p0.replace("#P,0,", "#P,255,") + p1.replace("#P,1,", "#P,0,"), 0)):      # 255 → 0 — обгортка, не стрибок
        rows, rep, whole = map_captures([cap(o + 1800 * 40 + 100, ru(o + 1800 * 40 + 100), body)], clock="lse")
        assert whole and [int(r["reading"]) for r in rows] == list(range(31001, 31041)) and {r["epoch"] for r in rows} == {0}, rep
        assert [m for m in rep if "обійшов" in m] == [m for m in rep if f"обійшов: {gone} " in m] and any("обійшов" in m for m in rep) is bool(gone), rep
    # різні пари нечитабельні в двох дампах — ряд бере кожну там, де вона ціла
    def spoil(body: str, k: int) -> str:
        return body.replace(f"{o + 1800 * k},0,{31000 + k},-1.5\n{o + 1800 * (k + 1)},0,{31001 + k},-1.5\n",
                            "#X,00000000000000ff\n")
    rows, rep, whole = map_captures([cap(o + 1800 * 60 + 100, ru(o + 1800 * 60 + 100), spoil(p0 + p1 + p2, 51)),
                                     cap(o + 1800 * 80 + 100, ru(o + 1800 * 80 + 100), spoil(p1 + p2 + p3, 53))])
    assert whole and [int(r["reading"]) for r in rows] == list(range(31001, 31081)), (len(rows), rep)
    # живлення зникло, BOOT ліг, а перший вимір ще в RAM: якір зчитування — не старій епосі
    boot = p1 + p2.replace(f"{o + 1800 * 60},0,31060,-1.5\n", "") + f"#R,0,1,{o + 1800 * 70},0,30\n"
    rows, rep, _ = map_captures([v[1], cap(o + 1800 * 70 + 100, u0 + 40 * day, boot)], clock="lse")
    assert len(rows) == 60 and int(rows[59]["utc_unix"]) - round(ru(o + 1800 * 60)) in (-1, 0, 1), (rows[59], rep)
    # файли не в порядку часу — нічого не губиться й не повторюється
    rows, rep, _ = map_captures([v[1], v[0]])
    assert len(rows) == 60 and any("порядок файлів" in m for m in rep), (len(rows), rep)
    assert all(r["utc_unix"] != "NA" for r in rows), rep
    # годинник, що міняє швидкість: ламана через середній якір тримає час, пряма крізь крайні — ні
    slow = [cap(o + 1800 * 20 + 100, u0, p0), cap(o + 1800 * 60 + 100, u0 + 72000 * 1.02, p0 + p1 + p2),
            cap(o + 1800 * 80 + 100, u0 + 72000 * 1.02 + 36000 * 0.98, p2 + p3)]
    rows, rep, _ = map_captures(slow)
    assert rows[59]["map"] == "piecewise" and abs(int(rows[59]["utc_unix"]) - (u0 + 72000 * 1.02 - 102)) <= 2, (rows[59], rep)
    # ── межі присуду (`judge`) ──
    def story(slots: list, rate: float, visits: tuple, temp: str = "-1.5") -> list[str]:
        """Візити на мітках `visits`, у журналі — лише `slots`; годинник пристрою біжить у (1 + rate) разів."""
        files = []
        for q in visits:
            seen = [int(o + 1800 * k) for k in slots if k <= q]
            body = f"#P,0,{seen[0]},0,30\n" + "".join(f"{t},0,{30000 + n},{temp}\n" for n, t in enumerate(seen))
            files.append(cap(o + 1800 * q + 100, at(q + 100 / 1800, rate), body))
        return files

    def at(k: float, rate: float = 0.0) -> float:
        return u0 + 1800 * k / (1 + rate)

    def verdict(want: str, files: list[str], m: float, u: float, *says: str, clock: str | None = "lsi") -> list[str]:
        lines, got = judge(files, m, u, clock)
        assert got == want and all(any(x in ln for ln in lines) for x in says), (want, got, says, lines)
        assert lines[-1].startswith("ЛОГЕР: "), lines
        return lines

    full, vis = list(range(1, 4801)), (40, 2400, 4800)                # 100 діб пристрою
    M, E = at(47.5), at(4800)
    for rate in (0.0, -0.075, 0.06):                                  # LSI на обох краях: справний логер — 100 %
        verdict("pass", story(full, rate, vis), at(47.5, rate), at(4800, rate), "запис: 100.0 %", "дожив")
    verdict("interim", story(full, 0.0, vis), M, at(9000), "живий на", "«відповіді немає»")
    for lost, want in ((6, "pass"), (8, "founder"), (22, "fail")):     # діб перерви; 8 — частка ще понад 90 %
        verdict(want, story([k for k in full if not 2000 <= k < 2000 + 48 * lost], 0.0, (40, 1900, 4800)), M, E,
                f"перерва {lost}.0 доби")
    # перерву на повільному LSI лічить сітка пристрою: 480 міток, не 480 / 0.925
    verdict("founder", story([k for k in full if not 2000 <= k < 2480], -0.075, (40, 1900, 4800)), at(47.5, -0.075),
            at(4800, -0.075), "пропущено 480")
    # логер мовчав одразу після монтажу · показ NA — це запис, не пропуск
    verdict("founder", story([k for k in full if not 45 <= k < 432], 0.0, vis), M, E, "вимірів 4369, пропущено 384")
    def rewire(k0: int, f) -> list[str]:
        """Справний ряд, у якого з мітки k0 (в останньому файлі) показ v став f(v)."""
        files = story(full, 0.0, vis)
        cells = [x.split(",") for x in files[-1].splitlines(keepends=True)]
        files[-1] = "".join(",".join([*c[:2], f(int(c[2])), *c[3:]] if c[0][0] == "9" and int(c[0]) >= o + 1800 * k0 else c) for c in cells)
        return files

    verdict("pass", rewire(2400, lambda v: "NA"), M, E, "без показу 2401 із 4753", "показ не стрибає: кроків 2350, звичайний 1 (у сосен 7–38), найбільший 1, межа 650")
    # дріт хибить від мітки 2500 до кінця — вирок логера той самий, а рядок датчика каже, від якого дня
    since = dt.datetime.fromtimestamp(at(2500), dt.timezone.utc).strftime("%Y-%m-%d")
    verdict("pass", rewire(2500, lambda v: str(v * 7919 % 65521)), M, E, f"показ СТРИБАЄ: 2301 із 4751 кроків, уперше {since}, востаннє 2026-03-04; звичайний")
    verdict("pass", rewire(2500, lambda v: str(v + 5000 * (v < 33500))), M, E,
            f"показ стрибнув, разів — 2, уперше {since}: кроків 4751, звичайний 1 (у сосен 7–38), найбільший 5001, межа 650 відліків — дотик, мороз")
    assert any("показ не стрибає" in x for x in judge(rewire(2500, lambda v: str(v + 5000)), M, E, "lsi", 5001)[0])
    def walk(*steps: int, quiet: int = 60, late: int = 0, leg: int = 0) -> list[tuple]:
        """Ряд для `leaps`: quiet спокійних вимірів, тоді кроки; останні мітки запізнено на late секунд, у відтинку leg."""
        out, v = [], 9000
        for n, d in enumerate([0] * quiet + list(steps)):
            v += d
            out.append((leg if n >= quiet else 0, 1800 * n + late * (n >= quiet), str(v), 1800))
        return out

    # межі: крок 650 ⊥ 651 · два рази ⊥ три · доба кроків ⊥ менше (але стрибок видно й тоді) · запізнілий тік ⊥ пропущена мітка
    for seq, says in ((walk(-JUMP), "показ не стрибає: кроків 59,"), (walk(-JUMP - 1), "стрибнув, разів — 1"), (walk(900, -900), "стрибнув, разів — 2"),
                      (walk(900, -900, 900), "СТРИБАЄ: 3 із 61"), (walk(quiet=JUMP_FEW + 2), f"показ не стрибає: кроків {JUMP_FEW},"),
                      (walk(quiet=JUMP_FEW + 1), f"судити рано: кроків {JUMP_FEW - 1},"), (walk(900, quiet=3), "стрибнув, разів — 1"),
                      (walk(900, late=25), "стрибнув, разів — 1"), (walk(900, late=1800), "показ не стрибає: кроків 58,"),
                      (walk(900, -900, leg=1), "показ не стрибає: кроків 58,"), (walk(900, 0, -900, leg=1), "стрибнув, разів — 1")):
        assert says in leaps(seq, JUMP, str)[0], (says, leaps(seq, JUMP, str))
    gaps = [(0, 0, "1", 1800), (0, 1800, "NA", 1800), (0, 3600, "60000", 1800), (0, 5400, "NA", 1800)]
    assert leaps(gaps, JUMP, str) == leaps([], JUMP, str) == (f"чи стрибає показ, судити рано: кроків 0, а треба від {JUMP_FEW}", "")
    third = [k for k in full if k < 41 or k % 3]                      # кожної третьої мітки немає: 67 %
    verdict("fail", story(third, 0.0, vis), M, E)
    verdict("interim", story(third, 0.0, vis), M, at(9000))           # до кінця вікна частка — ще не вирок
    verdict("fail", story([k for k in full if not 2000 <= k < 3056], 0.0, (40, 1900, 4800)), M, at(9000))   # перерва — вже
    # петля скидів раз на 1.25 і 1.6 каденсу: кожен проміжок «майже один», а густина — 80 і 62 %
    verdict("founder", story([1 + 1.25 * n for n in range(3839)], 0.0, vis), M, E, "запис: 80.0 %")
    verdict("fail", story([1 + 1.6 * n for n in range(2999)], 0.0, vis), M, E, "запис: 62.5 %")
    # логер став
    verdict("founder", story([k for k in full if k <= 4300], 0.0, vis), M, E, "ряд став", "вимірів 4253, пропущено 498")
    verdict("founder", story([k for k in full if k <= 4300], -0.075, vis), at(47.5, -0.075), at(4800.04, -0.075), "пропущено 498")
    verdict("fail", story([k for k in full if k <= 3700], 0.0, vis), M, E, "судить запис візиту")
    verdict("fail", story([k for k in full if k <= 44], 0.0, vis), M, E, "вимірів 0", "ряд став до монтажу")
    verdict("pass", story([k for k in full if k <= 4700], 0.0, vis), M, at(4600), "дожив")   # став після вікна
    verdict("pass", story(full, 0.0, (40, 4800)), at(2000), E, "вимірів 2801,")              # до монтажу — вдома
    # обрізаний останній файл і файл із чужою датою хоста нічого не доводять: судимо до останнього цілого візиту
    cut = story(full, 0.0, vis)
    late = [*story(full, 0.0, (40, 2400, 4000)), cut[2].rsplit("9", 700)[0]]
    verdict("interim", late, M, E, "повтори захоплення", "живий на")
    skew = cap(o + 1800 * 4800 + 100, E + 99 * day, "").replace(f"#H,{E + 99 * day + 1.2:.1f}", f"#H,{E:.1f}")
    verdict("interim", [*story(full, 0.0, (40, 2400)), skew], M, E)
    # живлення: елемент міняли; порожня епоха (BOOT ліг, виміру ще немає); календар скинувся до захоплення
    def swap(tail_rows: int, dev: int, u: float) -> str:
        body = cut[2].split("\n", 4)[-1].rsplit("#E", 1)[0] + f"#R,0,1,{o + 1800},0,30\n"
        return cap(dev, u, body + "".join(f"{o + 1800 * k},0,{20000 + k},-1.5\n" for k in range(1, tail_rows + 1)))

    verdict("founder", [*cut[:2], swap(0, o + 1900, E + 300)], M, E + 300, "скидались: 1")
    verdict("founder", [*cut[:2], cap(o + 60, E + 300, cut[2].split("\n", 4)[-1].rsplit("#E", 1)[0])], M, E + 300, "скидались: 1")
    # елемент сів за 21.2 доби до візиту: край перерви — за 29 діб від якоря, тож ± 0.3 доби ще не доводять провалу
    died = story([k for k in full if k <= 3782], 0.0, vis)
    died[2] = cap(o + 60, E + 300, died[2].split("\n", 4)[-1].rsplit("#E", 1)[0])
    verdict("founder", died, M, E, "перерва 21.2 доби", "± 0.3 — хід LSI", "ряд став")
    # нова епоха з одним якорем на LSI: швидкість невідома, але вся смуга каже те саме
    verdict("founder", [*cut, swap(100, o + 1800 * 100 + 100, at(4905))], M, at(4905), "по всій смузі LSI", "скидались: 1")
    verdict("fail", [cut[0], swap(100, o + 1800 * 100 + 100, at(9000))], M, at(9000), "по всій смузі LSI")
    verdict("na", cut[:1], M, E, "немає цілого захоплення після монтажу")
    # живлення блимнуло вдома, до монтажу: сліпа домашня епоха вироку не забирає й скидом не рахується
    home = f"#P,0,{o + 1800},0,30\n" + "".join(f"{o + 1800 * k},0,{n},-1.5\n" for n, k in enumerate(range(1, 9), 7))
    clean = [cap(o + 1800 * q + 100, at(q + 100 / 1800), home + f"#R,0,1,{o + 1800},0,30\n" + "".join(
        f"{o + 1800 * k},0,{30000 + k},-1.5\n" for k in range(1, q + 1))) for q in vis]
    verdict("pass", clean, M, E, "дожив", "запис: 100.0 %")
    # втрати живлення після мітки 3000: епоха на кожну (runs — скільки в ній вимірів), останній візит — на секунді dev останньої
    def losses(runs: tuple, dev: int, hole: range = range(0)) -> list[str]:
        files = story([k for k in full if k <= 3000 and k not in hole], 0.0, vis)
        lost = "".join(f"#R,0,1,{o + 1800},0,30\n" + "".join(f"{o + 1800 * k},0,{20000 + 1000 * e + k},-1.5\n" for k in range(1, n + 1))
                       for e, n in enumerate(runs))
        return [*files[:2], cap(dev, E + 100, files[2].split("\n", 4)[-1].rsplit("#E", 1)[0] + lost)]

    # елемент просів, ожив на 9 год і сів; його міняють і зчитують одразу — епоха без якоря тягнеться щонайдалі до ввімкнення
    for ck in ("lsi", "lse"):
        verdict("fail", losses((18,), o + 60), M, E, "перерва 18.6…37.1 доби", "скидались: 2", clock=ck)
    # LSI двічі блимнув перед єдиним візитом: на −7.8 % епохи налазять одна на одну, а решта смуги каже те саме — і провалу,
    # доведеного ще до блимань, вони не ховають
    verdict("founder", losses((400, 1400), o + 1800 * 1400 + 100), M, E, "найдовша перерва 0.1…2.0 доби", "пройшов", "скидались: 2")
    verdict("fail", losses((400, 1400), o + 1800 * 1400 + 100, range(500, 500 + 48 * 24)), M, E, "перерва 24.0 доби")
    # напруга просіла двічі, а календар ішов далі: темряви між епохами немає; третя втрата — вже з темрявою, і місце її відоме
    def dips(last: int) -> str:
        return f"#P,0,{o + 1800},0,30\n" + "".join((f"#R,0,1,{o + 1800 * k},0,30\n" if k in (3000, 3500) else "")
                                                  + f"{o + 1800 * k},0,{29999 + k},-1.5\n" for k in range(1, last + 1))
    for ck, says in (("lse", "запис: 100.0 %"), ("lsi", "по всій смузі LSI")):
        verdict("founder", [*cut[:2], cap(o + 1800 * 4800 + 100, E + 100, dips(4800))], M, E, says, "пройшов", "скидались: 2", clock=ck)
    tail = f"#R,0,1,{o + 1800},0,30\n" + "".join(f"{o + 1800 * k},0,{k},-1.5\n" for k in range(1, 821))
    verdict("founder", [*cut[:2], cap(o + 1800 * 820 + 100, E + 100, dips(3500) + tail)], M, E, "найдовша перерва 10.0 доби", clock="lse")
    # 25 діб без живлення, а далі просідання з живим календарем: уся темрява — перед першою з двох епох, на них її не ділимо
    late = "".join((f"#R,0,1,{o + 1800 * k},0,30\n" if k in (1, 301) else "") + f"{o + 1800 * k},0,{20000 + k},-1.5\n" for k in range(1, 601))
    verdict("fail", [*cut[:2], cap(o + 1800 * 600 + 100, E + 100, dips(2999) + late)], M, E, "найдовша перерва 25.0 доби", clock="lse")
    # темрява, одна пара, знову темрява, а тоді просідання на другому вимірі: перша пара нового календаря лягла пізніше за ту єдину, і файли не
    # кажуть, чи темрява була одна (24 доби), чи дві по 12; з двома такими парами — одна на 45 чи три по 15. Новий календар мусить уміститись
    # у темряву: 14-годинний у семигодинну не лізе, а двадцять чотири просідання за дві доби — не всі
    def relapse(dark: float, *lives: tuple) -> tuple[list[str], float]:
        """Після мітки 3000 — dark діб без живлення, тоді епохи (перша секунда календаря, вимірів). → файли, мить візиту."""
        body = story([k for k in full if k <= 3000], 0.0, vis)[2].split("\n", 4)[-1].rsplit("#E", 1)[0] + "".join(
            f"#R,0,1,{o + s},0,30\n" + "".join(f"{o + s + 1800 * k},0,{20000 + k},-1.5\n" for k in range(n)) for s, n in lives)
        end = lives[-1][0] + 1800 * lives[-1][1]
        return [*cut[:2], cap(o + end, at(3000) + dark * day + end, body)], at(3000) + dark * day + end

    for dark, lives, more, want, says in (
            (24, [(5, 2), (1806, 601)], 0, "founder", "12.0…24.0"), (45, [(5, 2), (1806, 2), (3700, 601)], 10, "interim", "15.0…45.0"),
            (0.3, [(5, 30), (55805, 601)], 0, "founder", "0.3"), (22, [*((5 + 7200 * k, 3) for k in range(24)), (172805, 601)], 0, "founder", "1.8…22.0")):
        files, end = relapse(dark, *lives)
        verdict(want, files, M, end + more * day, f"найдовша перерва {says} доби", clock="lse")
    # приймання коробки: новий елемент вставлено о 14:32:40, а --mounted — 14:32. Змонтована — його епоха, не перевірного
    verdict("interim", clean[:2], at(1) - 40, at(9000), "вимірів 2400, пропущено 0", "живлення не зникало")
    # пес, що скинув плату вдома, на столі, — не привід шукати поломку на дереві; той самий пес на дереві — привід
    def bite(files: list[str], spot: str) -> list[str]:
        """Пес скинув плату перед самим рядком spot."""
        return [re.sub(r"#E,(\d+)", lambda m: f"#E,{int(m[1]) + 1}", t.replace(spot, f"#R,0,4,{spot.split(',')[0]},0,30\n" + spot))
                if spot in t else t for t in files]

    for spot, seen in ((f"{o + 1800},0,7,-1.5\n", False), (f"{o + 1800 * 2000},0,32000,-1.5\n", True)):
        lines = judge(bite(clean, spot), M, E, "lsi")[0]
        assert any("живлення не зникало" in x for x in lines) and any("логер зависав" in x for x in lines) is seen, (seen, lines)
    # плата стала на мітці 2000, з неї знято цілий дамп, і її замінено: тишу до того візиту доведено, хоч би що писала вдома
    # запасна — з часу до заміни (since), на перевірному елементі (home), ті самі перші мітки, що стара (stop: шток обох на упорі), чи
    # й у файлі, знятому ще до останнього візиту старої (box)
    mute = story([k for k in full if k <= 2000], 0.0, (40, 1900, 4000))
    stop = "".join(mute[0].splitlines(keepends=True)[4:8])
    box = cap(o + 1800 * 3 + 100, at(2100), stop)
    def spare(since: int, *marks: int, before: str = f"#P,0,{o + 1800},0,30\n") -> list[str]:
        return [cap(o + 1800 * q + 100, at(since + q + 100 / 1800), before + f"#R,0,1,{o + 1800},0,30\n" + "".join(
            f"{o + 1800 * k},0,{20000 + k},-1.5\n" for k in range(1, q + 1))) for q in marks]

    for files, ck in (([*mute, *spare(4000, 10, 802)], "lsi"), ([*mute, *spare(2100, 1910, 2702)], "lsi"),
                      ([*mute, *spare(4000, 10, 802, before=home)], "lse"), ([*mute, *spare(2100, 1910, 2702, before=home)], "lsi"),
                      ([*mute[:2], *spare(2100, 300), mute[2], *spare(2100, 1910, 2702)], "lsi"),
                      ([*spare(-100, 40), *mute, *spare(-100, 4110, 4902)], "lsi"), ([*spare(2100, 1910, 2702), *mute], "lsi"),
                      ([*mute, *spare(2100, 1910, 2702, before=stop)], "lsi"),
                      ([*mute[:2], box, mute[2], *spare(4000, 10, 802, before=stop)], "lse")):
        lines = verdict("fail", files, M, E, "пропущено 1998", "перерва 41.7 доби від 2026-01-05", clock=ck)
        assert not any("логера за це не судимо" in x or "скидались" in x for x in lines), lines      # заміна — розрив ряду, не скид
    # пес кусав запасну ще вдома — в епосі без UTC чи в тій, що дожила до дерева, — тривоги немає; кусав на дереві, її чи стару, — є
    for spot, seen in ((f"{o + 1800},0,7,-1.5\n", False), (f"{o + 1800 * 1899},0,21899,-1.5\n", False),
                       (f"{o + 1800 * 1901},0,21901,-1.5\n", True), (f"{o + 1800 * 1000},0,30999,-1.5\n", True)):
        lines = judge(bite([*mute, *spare(2100, 1910, 2702, before=home)], spot), M, E, "lsi")[0]
        assert any("логер зависав" in x for x in lines) is seen, (spot, seen, lines)
    # справну плату замінено — розрив лише від її останнього візиту, і домашнього в ряді немає
    rows, rep, _ = map_captures([*cut[:2], *spare(2000, 410, 2802, before=home)])
    assert len(rows) == 4800 + 2 and any("домашні, відкинуто 408" in m for m in rep), (len(rows), rep)
    verdict("founder", [*cut[:2], *spare(2000, 410, 2802, before=home)], M, E, "пропущено 0", "найдовша перерва 0.0 доби", "ряд порвано")
    # нову зчитано за 45 хв після заміни, а на 25-ту добу живлення зникло на дві: перша її епоха має один якір, тож на LSI не має UTC, але
    # знято його вже після дампа старої — епоха дожила до дерева, і її 1200 вимірів не домашні
    run = f"#P,0,{o + 1800},0,30\n#R,0,1,{o + 1800},0,30\n" + "".join(f"{o + 1800 * k},0,{40000 + k},-1.5\n" for k in range(1, 1201))
    soon = cap(o + 3700, at(2402), "".join(run.splitlines(keepends=True)[:4]))
    lines = verdict("founder", [*cut[:2], soon, *spare(3696, 200, 1104, before=run)], M, E, "пройшов", "скидались: 1 · ряд порвано")
    assert not any("відкинуто" in x or "логера за це не судимо" in x for x in lines), lines
    # плату, що мовчала, замінили, а тоді повернули: котра з двох коли стояла, файли не кажуть. Запасна писала вдома, і її рядки закрили б
    # ту тишу, — «пройшов» тут сказати не можна. Відрізками, як велить план, кожен своє й каже: перша — «ПРОВАЛ», повернена — ціла
    again = cap(o + 1800 * 300 + 100, E + 100, mute[2].split("\n", 4)[-1].rsplit("#E", 1)[0] + f"#R,0,1,{o + 1800},0,30\n" + "".join(
        f"{o + 1800 * k},0,{40000 + k},-1.5\n" for k in range(1, 301)))
    for ck in ("lsi", "lse"):
        lines = verdict("founder", [*mute, *spare(-100, 4110, 4590), again], M, E, "не доведено", "відрізками (--plan, п. 3 є)", clock=ck)
        assert not any("пройшов" in x for x in lines), lines
    verdict("fail", mute, M, at(4000), "перерва 41.7 доби")
    verdict("na", [*mute, again], at(4500), E, "запис: 100.0 %", "живлення не зникало", clock="lse")
    # плата стала ще до монтажу, а запасна пише від дня заміни
    verdict("fail", [*story([k for k in full if k <= 44], 0.0, (40, 4000)), *spare(4000, 10, 802)], M, E, "перерва 82.3 доби")
    # на кварці: справний — чекає TOMST; швидкість поза межами кварцу — запис судимо, годинник — founder
    verdict("na", story(full, 0.0, vis), M, E, "годинник ще не суджено", "TOMST", clock="lse")
    verdict("founder", story(full, 0.03, vis), at(47.5, 0.03), at(4800, 0.03), "поза межами кварцу", "запис: 100.0 %", clock="lse")
    # розрив ряду: виміри затерло кільце — не провал логера
    verdict("founder", [v[0], v[2]], ru(o + 900), ru(o + 1800 * 80 + 100), "ряд порвано", clock="lse")
    far = [f"#P,{q},{o + 1800 * k},0,30\n" + "".join(f"{o + 1800 * n},0,{n},-1.5\n" for n in range(k, k + 2400))
           for q, k in ((0, 1), (9, 3900))]
    verdict("founder", [cap(o + 1800 * k + 100, ru(o + 1800 * k + 100), b) for k, b in ((2400, far[0]), (6299, far[1]))],
            ru(o + 900), ru(o + 1800 * 6299), "затерло кільце", clock="lse")
    # перший візит — коли кільце вже затерло весну: перерва від монтажу теж на розриві; те саме без install.txt
    ring = cap(o + 1800 * 6299 + 100, ru(o + 1800 * 6299 + 100), far[1])
    verdict("founder", [cap(o + 1800 * 40 + 100, ru(o + 1800 * 40 + 100), cut[0].split("\n", 4)[-1].rsplit("#E", 1)[0]), ring],
            ru(o + 1800 * 45), ru(o + 1800 * 6299), "затерло кільце", clock="lse")
    verdict("founder", [ring], ru(o + 1800 * 45), ru(o + 1800 * 6299), "затерло кільце", clock="lse")
    # --mounted — день отворів, а логер увімкнено за 24 доби: рядок каже, де шукати помилку, замість «пройшов» чи «провал»
    verdict("founder", cut, at(1) - 24 * day, E, "перерва 24.0 доби", "це день отворів, а не датчика; логера за це не судимо")
    # те саме кільце, а між візитами ще й зникало живлення: епоха без UTC на початку дампа — з дерева, не «домашня», бо плата та сама.
    # Скільки перед нею затерло, невідомо, тож вироку немає, а виміри в CSV лишаються рядками NA
    old = f"#P,9,{o + 1800 * 240},0,30\n" + "".join(f"{o + 1800 * k},0,{k},-1.5\n" for k in range(240, 480)) + f"#R,0,1,{o + 1800},0,30\n"
    turn = [*cut[:2], cap(o + 1800 * 900 + 100, at(4000), old + "".join(f"{o + 1800 * k},0,{20000 + k},-1.5\n" for k in range(1, 901)))]
    rows, rep, _ = map_captures(turn, "lse")
    assert len(rows) == 3540 and sum(r["utc_unix"] == "NA" for r in rows) == 240 and not any("домашн" in m for m in rep), (len(rows), rep)
    verdict("na", turn, M, at(4000), "немає вимірів або їхнього UTC", clock="lse")
    # каденс змінено посеред епохи: рядок несе каденс свого якоря
    mix = "".join(f"{o + 3600 * n},0,{n},-1.5\n" for n in range(1, 1201)) + f"#R,2,0,{o + 4321800},0,30\n" + "".join(
        f"{o + 4320000 + 1800 * n},0,{n},-1.5\n" for n in range(1, 2401))
    verdict("pass", [cap(o + 7300, at(4.1), f"#P,0,{o + 3600},0,60\n{o + 3600},0,1,-1.5\n{o + 7200},0,2,-1.5\n"),
                     cap(o + 8640100, E + 100, f"#P,0,{o + 3600},0,60\n" + mix)], at(4.5), E, "запис: 100.0 %")
    slack = mix[:mix.index("#R")] + f"#R,2,0,{o + 4321800},0,30\n" + "".join(   # після зміни — кожної другої мітки немає
        f"{o + 4320000 + 3600 * n},0,{n},-1.5\n" for n in range(1, 1201))
    verdict("fail", [cap(o + 7300, at(4.1), f"#P,0,{o + 3600},0,60\n{o + 3600},0,1,-1.5\n{o + 7200},0,2,-1.5\n"),
                     cap(o + 8640100, E + 100, f"#P,0,{o + 3600},0,60\n" + slack)], at(4.5), E, "запис: 66.6 %")
    # елемент міняли вже після вікна суду — скидом не рахується; порожній останній файл — не розрив ряду
    verdict("pass", [*cut, swap(100, o + 1800 * 100 + 100, at(4905))], M, at(4700), "дожив")
    verdict("interim", [*cut[:2], f"#S,{o + 1800 * 4800 + 100},0,1,1,0,9,0,0\n#H,{E + 100:.1f}\n"], M, E, "живий на", "дампа немає")
    # мороз
    verdict("pass", story(full, 0.0, vis, "NA"), M, E, "є в 0 із", "мороз не суджено")
    verdict("pass", story(full, 0.0, vis, "3.0"), M, E, "мороз: 0 год")
    assert not any("не суджено" in x for x in verdict("pass", story(full, 0.0, vis), M, E, "мороз: 2376 год"))
    # захоплення без одного рядка `#P`, повторене цілим: founder віддає обидва файли, і жоден вимір не лягає двічі
    def pages(k: int) -> str:
        return "".join(page(q, 1 + 400 * q, min(400, k - 400 * q)) for q in range(k // 400 + 1) if k > 400 * q)
    whole = [cap(o + 1800 * k + 100, at(k + 100 / 1800), pages(k)) for k in vis]
    for n, q in ((1, 0), (2, 7)):
        cracked = whole[n].replace(f"#P,{q},{o + 1800 * (1 + 400 * q)},0,30\n", "", 1)
        files = [*whole[:n], cracked, *whole[n:]]
        assert len(map_captures(files)[0]) == 4800, (n, q, len(map_captures(files)[0]))
        verdict("pass", files, M, E, "вимірів 4753, пропущено 0", "дожив")
    # битий файл, а перший вимір двох епох той самий (шток на упорі): номера, який цілий дамп підтверджує, не чіпаємо
    two = "".join(f"#R,0,1,{o + 1800},0,30\n#P,{q},{o + 1800},0,30\n{o + 1800},0,500,-1.5\n" + "".join(
        f"{o + 1800 * k},0,{100 * q + k},-1.5\n" for k in range(2, 5)) for q in (1, 2))
    again = cap(o + 7300, u0, two)
    rows, rep, _ = map_captures([again.replace(f"{o + 7200},0,204,-1.5\n", ""), again])
    assert [r["epoch"] for r in rows] == [0] * 4 + [1] * 4, (rows, rep)
    # биті обидва дампи, і в старшому немає рядків двох сторінок: номери розійшлись, а плата та сама — розриву немає
    rough = [v[1].replace(f"#P,1,{o + 1800 * 21},0,30\n", "").replace(f"#P,2,{o + 1800 * 41},0,30\n", ""),
             cap(o + 1800 * 80 + 100, ru(o + 1800 * 80 + 100), p0 + p1 + p2 + p3).replace(f"{o + 1800 * 70},0,31070,-1.5\n", "")]
    rep = map_captures(rough)[1]
    assert any("дамп зчитування неповний" in m for m in rep) and not any("РЯД ПОРВАНО" in m for m in rep), rep
    # якір без пари в дампі (одразу після першого запису — вимір ще в RAM) або без дампа — не призначено
    for early in (cap(o + 1900, u0, f"#P,0,{o + 1800},0,30\n#R,0,1,{o + 1800},0,30\n"), cap(o + 100, u0)):
        rows, rep, _ = map_captures([early, cap(o + 93700, ru(o + 93700), after)])
        assert all(r["utc_unix"] == "NA" for r in rows) and any("не доведено" in m for m in rep), rep
    rows, _, _ = map_captures([cap(o + 100, u0), cap(o + 93700, u0 + 90000, after)], clock="lse")
    assert [r["map"] for r in rows] == ["offset"] * 4 and rows[0]["utc_unix"] == str(u0 + 90000 - 91900), rows
    # дамп встановлення сам показує втрату живлення після пари — якір не до старої епохи
    lost = cap(o + 1850, u0, pair + f"#R,0,1,{o + 1800},0,30\n")
    rows, rep, _ = map_captures([lost, cap(o + 93700, ru(o + 93700), after)], clock="lse")
    assert any("не доведено" in m for m in rep), rep
    # втрата живлення після встановлення: друга епоха знову з 2000-01-01; кожен якір — своїй епосі
    newer = after + f"#R,0,1,{o + 1800},0,30\n{o + 1800},0,30990,-3.0\n{o + 3600},0,30991,-3.0\n"
    rows, rep, whole = map_captures([install, cap(o + 5000, u0 + 9 * day, newer)], clock="lse")
    assert whole and [r["epoch"] for r in rows] == [0, 0, 0, 0, 1, 1], rows
    assert rows[0]["utc_unix"] == str(u0 - 1900) and rows[4]["utc_unix"] == str(u0 + 9 * day - 3200), rows
    rows, _, _ = map_captures([install, cap(o + 5000, u0 + 9 * day, newer)])
    assert all(r["utc_unix"] == "NA" for r in rows), rows
    # елемент (план, п. 3 е): capture → заміна → ще один за 45 хв → наступний візит — на LSI час має кожен вимір. Заміна ДО capture лишає
    # без часу стару епоху, а без файла за 45 хв — нову: в обох по одному якорю
    fresh = after + f"#R,0,1,{o + 40},0,30\n{o + 40},0,33000,-2.0\n{o + 1840},0,33001,-2.0\n"
    then = cap(o + 10 * day, u0 + 90300 + 10 * day, fresh + f"{o + 3640},0,33002,-2.0\n{o + 5440},0,33003,-2.0\n")
    good, soon = cap(o + 93700, u0 + 90000, after), cap(o + 2700, u0 + 93000, fresh)
    rows, rep, _ = map_captures([install, good, soon, then])
    assert [r["map"][:6] for r in rows] == ["linear"] * 8 and rows[4]["utc_unix"] == str(u0 + 90340), (rows, rep)
    for files, lost in (([install, cap(o + 300, u0 + 90600, after), soon, then], 0), ([install, good, then], 1)):
        assert {r["epoch"] for r in map_captures(files)[0] if r["utc_unix"] == "NA"} == {lost}, files
    # кільце затерло епоху встановлення, а пізніша епоха несе ту саму пару на іншій сторінці: ключ не збігся
    rows, rep, _ = map_captures([install, cap(o + 50 * day, u0 + 100 * day, pair.replace("#P,0,", "#P,7,"))])
    assert all(r["utc_unix"] == "NA" for r in rows) and any("РЯД ПОРВАНО" in m for m in rep), (rows, rep)
    # навіть збіг разом із seq сторінки (обгортка 8-бітного seq) з великим розривом ловить гейт швидкості
    rows, rep, _ = map_captures([install, cap(o + 50 * day, u0 + 100 * day, pair)])
    assert all(r["map"] == "none-rate" for r in rows) and any("суперечать" in m for m in rep), (rows, rep)
    # обрізаний дамп зчитування: якір зчитування не призначається — епоха, якій він належить, могла не ввійти
    rows, rep, _ = map_captures([cap(o + 93700, ru(o + 93700), after).replace("#E,7\n", "")], clock="lse")
    assert all(r["utc_unix"] == "NA" for r in rows) and any("неповний" in m for m in rep), (rows, rep)
    # два захоплення за один візит (1 с розбіжності), потім сів елемент: лінія — крайніми якорями
    tail = after + f"{o + 90000},0,32000,-5.0\n{o + 91800},0,32001,-5.0\n{o + 180000},0,32050,-6.0\n"
    visit = after + f"{o + 90000},0,32000,-5.0\n{o + 91800},0,32001,-5.0\n"
    newer = tail + f"#R,0,1,{o + 1800},0,30\n{o + 1800},0,33000,-2.0\n{o + 3600},0,33001,-2.0\n"
    caps = [install, cap(o + 91900, ru(o + 91900), visit), cap(o + 91961, ru(o + 91960), visit),
            cap(o + 5000, u0 + 20 * day, newer)]
    rows, rep, _ = map_captures(caps)
    far = next(r for r in rows if r["board_s"] == o + 180000)
    assert far["map"] == "linear-extrap" and abs(int(far["utc_unix"]) - (u0 + 176300)) <= 3, (far, rep)
    # якорі одного файла, що розходяться, — файл без якоря
    bad = cap(o + 93700, ru(o + 93700), after).replace(f"#H,{ru(o + 93700) + 1.2:.1f}", f"#H,{ru(o + 93700) + 9:.1f}")
    rows, rep, _ = map_captures([install, bad])
    assert any("розходяться" in m for m in rep) and all(r["utc_unix"] == "NA" for r in rows), (rows, rep)
    # ключова пара в двох епохах — неоднозначно, не призначено
    twin = pair + f"#R,0,1,{o + 1800},0,30\n{o + 1800},0,31000,-1.5\n{o + 3600},0,31004,-1.5\n"
    rows, rep, _ = map_captures([install, cap(o + 5000, u0 + 9 * day, twin)], clock="lse")
    assert any("неоднозначно" in m for m in rep) and len(rows) == 4 and rows[0]["utc_unix"] == "NA", (rows, rep)
    # дамп встановлення обрізаний · у його останній епосі один вимір · пара без показу — не призначено
    single = f"#P,0,{o + 1800},0,30\n#R,0,1,{o + 1800},0,30\n{o + 1800},0,31000,-1.5\n"
    nas = pair.replace("31000,-1.5", "NA,-1.5").replace("31004,-1.5", "NA,-1.5")
    for early in (install.replace("#E,4\n", ""), cap(o + 1900, u0, single), cap(o + 3700, u0, nas)):
        rows, rep, _ = map_captures([early, cap(o + 93700, ru(o + 93700), after)])
        assert all(r["utc_unix"] == "NA" for r in rows) and any("не доведено" in m for m in rep), (early, rep)
    # мовчазний термометр: якір годиться, але `capture` попереджає; одна жива температура з двох — уже ні
    for body, silent in ((pair, False), (pair.replace("31000,-1.5", "31000,NA"), False),
                         (pair.replace("31000,-1.5", "31000,NA").replace("31004,-1.5", "31004,NA"), True)):
        key, why = install_key(parse_capture(cap(o + 3700, u0, body))["dump"])
        assert key is not None and temp_missing(key) is silent, (body, key, why)
    # розрив із годинником назад, BOOT із POWER_ON, TIME_SET — межі
    for extra in (f"#R,2,0,{o + 100},0,30\n{o + 100},0,5,NA\n", f"#R,0,1,{o + 9000},0,30\n{o + 9000},0,5,NA\n",
                  f"#R,1,0,{u0},1,30\n{u0},1,5,NA\n"):
        rows, _, _ = map_captures([cap(o + 93700, ru(o + 93700), after + extra)])
        assert rows[-1]["epoch"] == 1, (extra, rows)
    # якір зчитування після скиду календаря не мапить журнал
    rows, rep, _ = map_captures([cap(o + 10, u0, after)], clock="lse")
    assert all(r["utc_unix"] == "NA" for r in rows) and any("скинувся" in m for m in rep), rep
    # обрізаний і битий дамп
    _, rep, whole = map_captures([cap(o + 93700, u0, after).replace("#E,7\n", "")])
    assert not whole and any("обрізаний" in m for m in rep), rep
    _, _, whole = map_captures([cap(o + 93700, u0, after + f"{o + 9000},0,3x,NA\n#X,00ff\n", n=9)])
    assert not whole
    # джерело годинника — з останнього поля `#S`: кожна епоха судиться за своїм, `--clock` не потрібен
    def src(text: str, code: str) -> str:
        return re.sub(r"(#S,.*)", rf"\1,{code}", text)

    for code, how in (("0", ("none-lsi", "lsi")), ("1", ("offset", "lse")), ("2", ("none-lsi", "lsi")), ("7", ("none-lsi", "lsi"))):
        rows, _, _ = map_captures([src(cap(o + 93700, u0 + 90000, after), code)])
        assert {(r["map"], r["clock"]) for r in rows} == {how}, (code, rows)
    # кварц став між візитами: перша епоха на ньому з одним якорем, друга — на LSI, що спішить на 3 %
    fell = after + f"#R,0,4,{o + 5},0,30\n{o + 5},0,40001,-2.0\n{o + 1805},0,40002,-2.0\n"
    seen = [src(install, "1"), src(cap(o + 2000, u0 + 9 * day, fell), "2"), src(cap(o + 39080, u0 + 9 * day + 36000, fell), "2")]
    rows, rep, _ = map_captures(seen)
    assert [(r["epoch"], r["map"].split("-")[0], r["clock"]) for r in rows] == [(0, "offset", "lse")] * 4 + [(1, "linear", "lsi")] * 2, (rows, rep)
    # назване суперечить полю — видно; згодне чи старий файл без поля — ні; два джерела в одній епосі — чужий якір
    assert "файла 2 каже lsi" in clock_clash(seen, "lse") and not clock_clash([seen[0], install], "lse") and not clock_clash([install], "lsi")
    rows, rep, _ = map_captures([seen[0], src(cap(o + 93700, ru(o + 93700), after), "0")])
    assert all(r["utc_unix"] == "NA" for r in rows) and any("різні джерела" in m for m in rep), (rows, rep)
    # рядок `#S` без поля (обрізаний чи старий образ) не робить кварцу LSI: ні в одному файлі, ні в самому файлі
    half = seen[0].replace(",1\n#H", "\n#H", 1)
    assert parse_capture(half)["clock"] == "lse" and parse_capture(install)["clock"] is None, half
    assert {r["clock"] for r in map_captures([half])[0]} == {"lse"}
    for quiet in range(3):
        verdict("na", [t if n == quiet else src(t, "1") for n, t in enumerate(cut)], M, E, "судить 11_tomst", clock=None)
    # у файлі два джерела (кварц помер між натисканнями RST): якір — перший, тож і джерело його
    both = src(install, "1").replace(",1\n", ",2\n").replace(",2\n", ",1\n", 1)
    assert parse_capture(both)["clock"] == "lse", both
    # джерела не каже жоден рядок — LSI, але вголос
    assert any("взято LSI" in m for m in map_captures([install])[1]) and not any("взято LSI" in m for m in map_captures(seen)[1])
    # межа кварцу ±200 ppm — з обох боків; за нею — без UTC, доки не названо --clock lsi: тоді UTC є, а в CSV — позначка
    for ppm, how in ((190, "piecewise"), (-190, "piecewise"), (210, "none-rate"), (-210, "none-rate")):
        rows, _, _ = map_captures([src(t, "1") for t in story(full, ppm * 1e-6, vis)])
        assert {r["map"].split("-extrap")[0] for r in rows} == {how}, (ppm, {r["map"] for r in rows})
    stood = [src(t, "1") for t in story(full, -400e-6, vis)]
    rows, rep, _ = map_captures(stood, "lsi")
    assert {(r["map"], r["clock"]) for r in rows} <= {("piecewise@lsi", "lse"), ("piecewise-extrap@lsi", "lse")} and any("@lsi" in m for m in rep), rep
    assert not any("@" in r["map"] for r in map_captures([src(t, "0") for t in cut], "lsi")[0])
    # після простою міняли елемент, і нова епоха має один візит: `--clock lsi` повертає UTC першій і не забирає в другої, а `judge`,
    # що ставить його сам, 22.5 доби мовчання нової епохи лічить без ± на хід LSI
    fresh = [k for k in range(1, 1601) if not 200 <= k < 1280]
    back = [*stood[:2], src(cap(o + 1800 * 1600 + 100, E, stood[1].split("\n", 4)[-1].rsplit("#E", 1)[0] + f"#R,0,1,{o + 1800},0,30\n"
                                + "".join(f"{o + 1800 * k},0,{20000 + k},-1.5\n" for k in fresh)), "1")]
    maps = {(r["epoch"], r["map"].replace("-extrap", ""), r["utc_unix"] == "NA") for r in map_captures(back, "lsi")[0]}
    assert maps == {(0, "linear@lsi", False), (1, "offset", False)}, maps
    verdict("fail", back, M, E, "перерва 22.5 доби", "map --clock lsi", clock=None)
    verdict("founder", stood, M, E, "(±200 ppm)", "map --clock lsi", clock=None)
    # якорі епохи суперечать: на LSI рядок годинника про кварц мовчить, а домашня епоха кварцу дерева не судить
    def life(*hosts: int) -> list[str]:            # епохи по 20 год, у кожній два візити; hosts — скільки це за годинником хоста
        out, body, t = [], f"#P,0,{o + 1800},0,30\n", u0
        for e, host in enumerate(hosts):
            runs = [f"#R,0,1,{o + 1800},0,30\n" + "".join(f"{o + 1800 * k},0,{1000 * e + k},-1.5\n" for k in range(1, n + 1)) for n in (2, 40)]
            out += [cap(o + 3700, t, body + runs[0]), cap(o + 72100, t + host, body + runs[1])]
            body, t = body + runs[1], t + host + 2 * day
        return out
    for texts, code, m, says in ((life(68400, 136800, 68400), "0", u0 + 3600, "ішов від LSI — не судимо"),
                                 (life(136800, 68400), "1", u0 + 136800 + 2 * day + 3600, "судить 11_tomst")):
        lines, _ = judge([src(t, code) for t in texts], m, m + 9 * day, None)
        assert any(says in ln for ln in lines) and any("суперечать" in ln for ln in lines), lines
    verdict("na", [src(t, "1") for t in cut], M, E, "TOMST", "годинник ще не суджено", clock=None)
    verdict("pass", [src(t, "2") for t in cut], M, E, "ішов від LSI — не судимо", clock=None)
    verdict("founder", [*(src(t, "1") for t in cut), src(swap(100, o + 1800 * 100 + 100, at(4905)), "2")], M, at(4905),
            "кварц став посеред ряду", "по всій смузі LSI", clock=None)
    # на кварці край перерви відомий точно: ті самі 21.2 доби, що на LSI ще не провал, тут — провал
    verdict("fail", [src(t, "1") for t in died], M, E, "перерва 21.2 доби", clock=None)
    # домашня епоха на LSI, на дереві — кварц: годинник судимо за тим, від чого він ішов після монтажу
    before = src(cap(o + 1800 * 8 + 100, u0 - 5 * day, home), "0")
    verdict("na", [before, *(src(t, "1") for t in clean)], M, E, "TOMST", clock=None)
    # що план (п. 4) велить шукати біля дерева, те `judge` на справному ряді й друкує
    fine, four = "\n".join(verdict("interim", cut[:2], M, E)), PLAN[PLAN.index("\n4. "):PLAN.index("\n5. ")]
    assert all(x in four and x in fine for x in ("пройшов", "живлення не зникало", "без показу 0", "показ не стрибає", "ЛОГЕР: проміжно")), fine
    assert "на упорі" in four and "на упорі" not in fine, fine
    # що друкує `capture`, коли файл цілий: останній вимір; упор — без «⚠️», бо вільний шток теж на упорі
    class Port:
        def __init__(self, text: str):
            self.left = text.encode()

        def read(self, n: int) -> bytes:
            got, self.left = self.left[:n], self.left[n:]
            return got

        def write(self, data: bytes) -> None:
            pass

        def flush(self) -> None:
            pass
    def visit(body: str, want: int = 0) -> str:
        said = io.StringIO()
        with contextlib.redirect_stdout(said):
            rc = capture(Port(f"#S,{o + 3700},0,1,1,0,9,0,0,1\n{body}#E,{len(body.splitlines()) if want == 0 else 99}\n"), io.StringIO(), 5.0)
        text = said.getvalue()
        assert rc == want and text.startswith("на візиті TOMST зчитують ПЕРШИМ") and ("дві копії" in text) is (rc == 0), (rc, text)
        assert "⚠️" not in text, text
        return text

    visit(pair, 4)                                 # неповний дамп копіювати рано: спершу повторити
    for last, edge in (("31004", False), ("99", True), ("100", False), ("65420", False), ("65421", True), ("NA", False)):
        text = visit(pair.replace("31004", last))
        assert f"вимірів 2, останній показ {last}, температура -1.5 °C" in text and ("показ на упорі" in text) is edge, (last, text)
    # стрибки `capture` лічить від попередньої кнопки: до неї датчик рухали руками; кнопки ще не було — від початку запису
    def row(k: int, v: int) -> str:
        return f"{o + 1800 * k},0,{v},-1.5\n"

    def button(k: int, code: int = 2) -> str:
        return f"#R,0,{code},{o + 1800 * k},0,30\n"

    loose = "".join(row(k, 60000 * (k % 2)) for k in range(3, 9))
    still = pair + button(3) + loose + button(9) + "".join(row(k, 31000 + k) for k in range(9, 69))
    said = visit(pair + loose)
    assert "— від початку запису показ СТРИБАЄ: 6 із 6 кроків, уперше ≈ 2.5 год тому, востаннє ≈ 0.0 год тому; звичайний" in said, said
    assert ". Датчик ще не на дереві — це норма, далі не читати. На дереві — стовбур так" in said and said.count("не вірити") == 1, said
    assert "від попередньої кнопки, 1.2 доби тому, показ не стрибає: кроків 58, звичайний 1 (у сосен 7–38), найбільший 1," in visit(still), visit(still)
    assert "норма" not in visit(still) and "На дереві — дотик" in visit(still + row(69, 40000))
    assert "показ стрибнув, разів — 1, уперше ≈ 0.0 год тому: кроків 59," in visit(still + row(69, 40000))
    # порт намок за годину до візиту: рядок каже вік «кнопки» й хто судить, а не «не стрибає»
    said = visit(pair + loose + button(9) + "".join(row(k, 5) for k in (9, 10, 11)))
    assert "від попередньої кнопки, 1.0 год тому, чи стрибає показ, судити рано: кроків 1, а треба від 48; якщо тоді" in said, said
    assert "намок порт" not in visit(still) and "намок порт" not in visit(pair)
    # раму рухали руками: крок через кнопку (код 2) й перший після неї — не стрибки ні для `capture`, ні для `judge`; скид пса (4) їх не ховає
    def diary(last: int, code: int) -> str:
        return f"#P,0,{o + 1800},0,30\n" + "".join((button(k, code) if k == 500 else "") + row(k, 31000 + 700 * (k == 500)) for k in range(1, last + 1))
    for code, says in ((2, "показ не стрибає"), (4, "показ стрибнув, разів — 2")):
        files = [cap(o + 1800 * q + 100, at(q + 100 / 1800), diary(q, code)) for q in (40, 900)]
        assert says in visit(diary(900, code)) and any(says in x for x in judge(files, M, E, None)[0]), says
    # порт не відкрився чи кабель вискочив посеред дампа — рядок і код 1, не трейсбек; файл не записався — теж, але порт тут ні до чого,
    # і «файл цілий» про нього не сказано
    class Lost(OSError):
        """serial.SerialException."""

    class Unplugged(Port):
        def __enter__(self):
            return self

        def __exit__(self, *_) -> None:
            pass

        def read(self, n: int) -> bytes:
            if not self.left:
                raise Lost(6, "Device not configured")
            return super().read(n)

    soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
    dump = f"#S,{o + 3700},0,1,1,0,9,0,0,1\n{pair}"
    for port, out, disk, why in ((Lost(2, "could not open port x"), "a.txt", soft, "термінал"), (Unplugged(dump), "a.txt", soft, "термінал"),
                                 (Unplugged(dump + "#E,4\n"), "теки немає/a.txt", soft, "No such file"), (Unplugged(dump + "#E,4\n"), "a.txt", 150, "File too large")):
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()) as told, \
                mock.patch.dict(sys.modules, serial=mock.Mock(Serial=mock.Mock(side_effect=[port]), SerialException=Lost)), \
                mock.patch.object(sys, "argv", ["08", "capture", "--port", "x", "--out", str(Path(tmp) / out)]):
            resource.setrlimit(resource.RLIMIT_FSIZE, (disk, hard))      # далі ОС у файл не пише, як на повному диску
            try:
                rc = main()
            finally:
                resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
        text = told.getvalue()
        assert rc == 1 and why in text and "зніми ще раз" in text and "файл цілий" not in text, (rc, why, text)
        assert ("термінал" in text) is (why == "термінал"), text
    # прапорець «час виставлено»: UTC календаря — лише без якоря
    rows, _, _ = map_captures(["#S,1,0,1,1,0,2,0,0\n" + f"{u0},1,5,NA\n#E,1\n"])
    assert rows[0]["map"] == "device-utc" and rows[0]["utc_unix"] == str(u0), rows
    # чого план вимагає на кожному візиті: порядок (фото → TOMST → напруга → зчитувач → рама → дріт → елемент → judge → дві копії)
    order = [PLAN.index(x) for x in ("cd ~/pilot_2027", "«як знайшов» — ДО", "TOMST — ПЕРШИМ", "елемента — лише зміряти, ДО кнопки", "readout_<дата>.txt   +",
                                     "виліт стрижня, смола", "--compare tree_set_2.csv", "Елемент міняти лише ПІСЛЯ г", " judge install.txt", "дві копії",
                                     "не прочитано обидві")]
    assert order == sorted(order) and "мінят" not in PLAN[order[1]:order[4]], order
    for wrong in ("--prot", "--wait=2хв"):               # описка в ключі чи не число — «аргументи», а не «плата відповіла помилкою»
        got = subprocess.run([sys.executable, "-B", __file__, "capture", wrong], capture_output=True, text=True)
        assert got.returncode == 1 and got.stderr.startswith("❌ "), (wrong, got)
    print("✅ selftest: мапа й extrap, шов візитів і розрив, межі присуду, доказ якоря парою, межі епох, гейт швидкості, візит із двох "
          "захоплень, обрізаний дамп, джерело годинника з `#S`, «показ стрибає», нагадування візиту й описка в ключі")
    return 0


# ── main ──────────────────────────────────────────────────────────────────────

def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda said: sys.exit(f"❌ {said} — усі ключі: --help")       # код 1; сам argparse вийшов би з 2, а це «плата відповіла помилкою» чи «не обчислено»
    p.add_argument("mode", nargs="?", choices=("capture", "map", "judge"))
    p.add_argument("files", nargs="*", help="map · judge: файли захоплень у порядку часу")
    p.add_argument("--port")
    p.add_argument("--baud", type=int, default=115200)
    p.add_argument("--wait", type=float, default=120.0, help="capture: секунд на банер і на дамп")
    p.add_argument("--clock", choices=("lsi", "lse"),
                   help="джерело RTC, якщо рядок `#S` його не несе: map — типово lsi; judge — назвати треба (lse дозволяє сталий зсув від одного якоря)")
    p.add_argument("--mounted", help="judge: мить, коли на дереві став датчик (не день отворів), з поясом, напр. 2027-04-17T15:00+03:00")
    p.add_argument("--until", default=JUDGE_UNTIL, help="judge: кінець вікна суду (типово — з присуду)")
    p.add_argument("--jump", type=int, default=JUMP,
                   help="capture · judge: межа кроку між сусідніми показами, відліків (підстава й застереження — у коді)")
    p.add_argument("--out")
    p.add_argument("--force", action="store_true", help="перезаписати наявний --out")
    p.add_argument("--plan", action="store_true")
    p.add_argument("--selftest", action="store_true")
    args = p.parse_args()

    if args.selftest:
        return selftest()
    if args.plan or args.mode is None:
        print(PLAN)
        return 0
    if args.out and Path(args.out).exists() and not args.force:
        print(f"❌ {args.out} уже є — інше --out або --force")
        return 1

    if args.mode == "map":
        if not args.files:
            print("❌ map: потрібен щонайменше один файл захоплення")
            return 1
        texts = [Path(f).read_text(encoding="ascii", errors="replace") for f in args.files]
        clash = clock_clash(texts, args.clock)
        if clash and args.clock == "lse":          # сталий зсув від одного якоря на годиннику, що хибить на відсотки
            print(f"❌ {clash}: прибери --clock — джерело кожної епохи дає сам файл")
            return 1
        if clash:
            print(f"⚠️  {clash}: UTC ставлю в межах LSI, у стовпчику `map` — «@lsi». Це для кварцу, що часом стояв; чи годинник "
                  f"у межах присуду, каже лише 11_tomst_rhythm.py", file=sys.stderr)
        rows, report, whole = map_captures(texts, args.clock)
        if args.out:
            with open(args.out, "w", newline="") as fh:
                write_csv(fh, rows)
        else:
            write_csv(sys.stdout, rows)
        for m in report:
            print(f"— {m}", file=sys.stderr)
        return 0 if whole else 2

    if args.mode == "judge":
        try:
            mounted, until = (dt.datetime.fromisoformat(x or "") for x in (args.mounted, args.until))
        except ValueError:
            mounted = until = dt.datetime.min
        texts = [Path(f).read_text(encoding="ascii", errors="replace") for f in args.files]
        known = args.clock or any(parse_capture(t)["clock"] for t in texts)
        if not texts or not known or mounted.tzinfo is None or until.tzinfo is None or mounted >= until:
            print("❌ judge: потрібні файли захоплень, --clock lsi|lse (джерело RTC, якщо `#S` його не несе) і --mounted у формі "
                  "2027-04-17T15:00+03:00 — коли став датчик (пояс обовʼязково: +02:00 до 28 березня, +03:00 після), раніше за --until")
            return 1
        if clash := clock_clash(texts, args.clock):
            print(f"❌ {clash}: прибери --clock — джерело кожної епохи дає сам файл")
            return 1
        lines, verdict = judge(texts, mounted.timestamp(), until.timestamp(), args.clock, args.jump)
        print("\n".join(lines))
        return {"pass": 0, "founder": 3, "fail": 4, "interim": 5}.get(verdict, 2)

    if not args.port or not args.out:
        print("❌ capture: потрібні --port і --out")
        return 1
    try:
        import termios

        import serial  # type: ignore
    except ImportError:
        print(f"❌ у {sys.executable} немає pyserial — RUNBOOK §0, рядок «Python»; або --plan")
        return 1
    try:                                           # exclusive — замок: поруч міг лишитись термінал, і рядки ділились би навпіл
        with serial.Serial(args.port, args.baud, timeout=0.2, exclusive=True) as ser, open(args.out, "w") as fh:
            fh.write(f"# 08_logger_readout capture {dt.datetime.now(dt.timezone.utc).isoformat()} port={args.port}\n")
            return capture(ser, fh, args.wait, args.jump)
    except KeyboardInterrupt:
        print("\n— перервано (Ctrl-C)")
        return 130
    except (OSError, termios.error) as e:          # порту немає, його тримають чи вискочив кабель; flush() pyserial кидає termios.error
        port = isinstance(e, (serial.SerialException, termios.error))
        print(f"❌ {e} — " + ("закрий термінал, що тримає порт, звір імʼя (`ls /dev/cu.*`) й кабель" if port else
                             "це файл, не порт: звір --out і місце на диску") + "; зніми ще раз")
        return 1


if __name__ == "__main__":
    sys.exit(main())
