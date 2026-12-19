# Логер зимового світла на грані стовбура — запити CiK Solutions · Tempcon · MERA (HOBO MX2309 ×1)

> RFQ-аркуш, **не канон** · ⏳ Станом на 2026-11-10 · **CIK відповів 2026-11-10 — другий раунд (Tempcon `info@tempcon.co.uk` · MERA `sprzedaz@mera-sp.pl`, копія `mera@mera-sp.pl` — видимий текст їхніх сайтів, звірено 2026-11-10) і подяку CIK надіслано 2026-11-10 на «так» founder-а — §2a** · стан — [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54 (замовлення надіслано 2026-11-16 — блок «Order block (EN) — MERA»; ⊕ ⚖️ founder 2026-11-22 «не беремо» — проформу не оплачуємо, блок «Withdrawal block (EN) — MERA») · предмет, вимоги, прилад і канал — [`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §2 (⚖️ founder 2026-10-27; склад — один прилад на південній грані проти ERA5, ⚖️ founder 2026-11-09, там же ⊕), тут не переказуються · адресат — CiK Solutions GmbH (Карлсруе), `info@cik-solutions.com` — видимий текст шапки й сторінки доставки сайту, звірено 2026-11-09 · **надіслано 2026-11-09 на «так» founder-а** (журнал надісланого — корпус памʼяті; нагадування не знадобилось — CIK відповів 2026-11-10 і перенаправив на дистрибʼюторів, §2a).

## 0. Як користуватись

1. **Це запит, не замовлення.** Замовлення й оплата — 👤 founder після відповіді; лист нічого не купує.
2. **Що закрито сайтом CIK до тексту** (браузер, `cik-solutions.com`, 2026-11-09 — правило `legal-business` §Доменні правила #14):
   - сторінка «Zahlung und Versand»: тарифи доставки названо лише для Німеччини, Австрії й Швейцарії; оплата рахунком — лише для адрес у Німеччині; передоплата переказом, PayPal і картка — є;
   - AGB (редакція 14.04.2022, п. 1.1) діють щодо «gewerblichen Kunden», а форма контакту вимагає поле «Firma» — тож голос покупця в листі — ФОП founder-а, щабель 2 драбини [`rfq_registry`](rfq_registry.md) §3: сферу дії AGB — комерційні клієнти — вендор опублікував заздалегідь, і ми читаємо її як вимогу субʼєкта господарювання;
   - картка MX2309: €550 без ПДВ, «Verfügbar, Lieferzeit 5-8 Werktage» — ті самі числа, що в аркуші §2 від 2026-10-27, тож окремого питання про наявність лист не ставить (⊕ 2026-11-10: складу ця позначка не означала — §2a); «Lieferumfang» — логер, гвинти, стяжки, батарею не названо.
3. **Що лишилось питанням і чому.** Батарея — проханням підтвердити: пошук на сайті Onset прямої відповіді не дав (каталог рендерить JS), тобто це сліпа зона приладу, а не відповідь. Доставку в Україну й покупця-ФОП знає лише продавець.
4. **Відповідь «ні» на доставку й на пересилку** → запасний канал Tempcon (аркуш §2 «Канал»), окремим листом на «так». ⊕ 2026-11-10: відповідь — не «ні», а перенаправлення на дистрибʼютора для України зі строком, що забирає грудень, тож другий раунд — паралельно Tempcon і MERA (§2a).

## 1. Звідки кожен пункт листа — і що з нього свідомо прибрано

| Пункт | Звідки | Свідомо НЕМАЄ |
|---|---|---|
| Абзац 1 (що й навіщо) | аркуш §0, §3 (грудень–лютий) | R, ERA5, модель `110`, PV на куполі, назва проєкту — вендорові вони не потрібні |
| Абзац 2 (що вже прочитали) | §0 п. 2 цього аркуша | наше прочитання AGB як вимоги — поданий факт, без висновку за CIK |
| 1. Доставка | аркуш §2 «Канал», найслабша ланка (1) | місто й адреса — дає founder у мить замовлення; адреси пересилки в ЄС у дереві немає |
| 2. Покупець і оплата | AGB п. 1.1; драбина `rfq_registry` §3 | реквізити ФОП — лише в рахунку, не в листі |
| 3. Батарея | аркуш §2 «Канал» («чи стоїть батарея»); Lieferumfang CIK | — |

Немає також: питання про наявність (сайт каже «Verfügbar»), фіксатора 2003S і партії приладів (склад — один прилад без опори), трекер-ID, канон-рефів, дат і гліфів (`copy_region_check`).

## 2. Dispatch checklist

- [x] ⚖️ «так» founder-а на версію на один прилад і на голос покупця — ФОП (§0 п. 2); ціну й «Verfügbar» переміряно на картці в день відправки
- [x] 👤 після відповіді: замовлення (CIK перенаправив на MERA; замовлено в MERA 2026-11-16 — §2a, блок «Order block (EN) — MERA»; оплата — ⊕ не відбудеться: ⚖️ founder 2026-11-22 «не беремо», блок відмови нижче); ціни з відповіді — у дерево не йдуть (`legal-business` §Межі #3), лише висновок про канал і строк
- [ ] 👤 другий раунд (§2a, надіслано 2026-11-10; «In stock» Tempcon переміряно в мить відправки): після відповідей — замовлення тому, хто першим підтвердить склад і доставку до кінця листопада (⚖️ варіант §2a); нагадування — за `rfq_registry` §3. ⊕ 2026-11-10: Tempcon відмовив, умову «до кінця листопада» не виконує жоден канал — строк MERA прийнято (⚖️ founder 2026-11-10, §2a); адресу доставки надіслано 17:55 (dispatch-блок «reply to MERA») — чекаємо котирування [⊕ 2026-11-16: нагадування надіслано 09:46 — блок «Reminder block (EN) — MERA»] ⊕ 2026-11-16: MERA — котирування отримано, замовлення надіслано, проформу отримано; передоплата — 👤, стан — [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54. ⊕ 2026-11-22: ⚖️ founder «не беремо» — передоплати не буде, замовлення не відбудеться (блок «Withdrawal block (EN) — MERA»).

---

## 📤 Dispatch block (EN) — CiK Solutions email

> **Репо-нота (у лист НЕ йде).** Несе дзеркала: €550 і 5–8 робочих днів — картка CIK (§0 п. 2); грудень–лютий — аркуш §3. Мова — англійська: сайт CIK має EN-версію, лист дозволяє відповідати німецькою.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

**Subject line:** Enquiry: 1 × HOBO MX2309, delivery to Ukraine by the end of November

Dear CiK Solutions team,

I would like to buy **one HOBO MX2309** data logger (temperature, RH and solar radiation). It is for a winter field measurement of sunlight on the face of a tree trunk in Ukraine. The measurement runs from early December to the end of February, so I need the logger in Ukraine by the end of November.

Your shop lists the MX2309 at €550, available, with delivery in 5–8 working days. Your shipping page names Germany, Austria and Switzerland, and your terms apply to commercial customers, so I have a few questions before ordering. This is an enquiry, not yet an order. Inline answers in this email are fine, in English or German.

1. **Delivery to Ukraine.** Can you ship to Ukraine? If yes, please give the total price including delivery, the carrier and the expected delivery time. If not, can you ship to an address in the EU that I would give you, for onward forwarding, and how would the invoice be made out in that case?
2. **Buyer and payment.** The buyer would be my sole proprietorship registered in Ukraine (an individual entrepreneur). Do you accept such a customer, and which payment methods are open to a customer outside the EU?
3. **Battery.** Your delivery scope lists the logger, screws and cable ties. Please confirm that the logger ships with its battery installed.

Thank you in advance.

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

---

## 2a. Після відповіді CIK (2026-11-10) — другий раунд: Tempcon і дистрибʼютор HOBO для України

> **Що відповів CIK — наш висновок, не їхні операційні факти** (`legal-business` §Межі #3; текст листа — у скриньці, журнал — корпус памʼяті): напряму не везуть, перенаправляють на дистрибʼютора HOBO для України — MERA Sp. z o.o. (Польща); як запасний канал оформлять самі, але зі строком, що забирає грудень сезону. ⚠️ Позначка «доступно» на картці CIK, на якій стояв §0 п. 2, складу не означала — тож склад тут судить лише відповідь продавця або живий лічильник залишку, не статус картки.
>
> **Канали другого раунду** (звірено 2026-11-10, браузер): **Tempcon** — картка MX2309 «In stock, only 2 left», ціна без ПДВ та сама, що в аркуші §2 від 2026-10-27, «We ship worldwide» (аркуш §2 «Канал»; ⊕ того ж дня відповідь спростувала його для HOBO: територія Tempcon — лише UK/IE, абзац нижче); видима адреса — `info@tempcon.co.uk` на сторінці контактів (там же форма «Request a quote»). **MERA** — видимий текст сайту `mera-sp.pl`: `sprzedaz@mera-sp.pl` (продажі) і `mera@mera-sp.pl`; адреса з картинки CIK стоїть на іншому домені (`.com.pl`), тож за `legal-business` §Доменні правила #6 лист іде на адреси з сайту. Пошук сайту MERA за «HOBO» не відпрацював (редирект задвоїв параметр), пошуковик сторінки MX2309 на їхньому домені не дав — це межа приладу, не «у MERA немає».
>
> **MERA відповів того ж дня — наш висновок:** зі складу не може; через них строк забирає ≈ тиждень грудня; для котирування потрібна адреса доставки (ціна транспорту); запропонований замінник — MX2308 — аркуш §2 уже відкинув (PAR-сенсор, лише видима смуга, а R судиться проти повного GHI). Тож MERA — запасний канал, Tempcon — провідний, доки підтверджує склад; адресу доставки MERA для котирування — лише якщо Tempcon склад не підтвердить (⚖️ founder 2026-11-10, за рекомендацією: «Так, саме так» — нога HW.54; спрацювало того ж дня, абзац Tempcon нижче).
>
> **Tempcon відповів того ж дня — наш висновок:** він офіційний дистрибʼютор Onset лише для Великої Британії та Ірландії й поза ними не постачає; запит передасть в Onset, щоб місцевий дистрибʼютор звʼязався з нами. Тож умова адреси MERA (⚖️ founder 2026-11-10, «Так, саме так») спрацювала; CIK — запасний. Але правилу замовлення з варіанту нижче («до кінця листопада») тепер не відповідає жоден канал: MERA ≈ перший тиждень грудня, CIK ≈ 6 тижнів. **Подання (не присуд):** прийняти строк MERA і просити котирування зараз — адреса доставки, текст — dispatch-блок «reply to MERA»; рішення купувати — після ціни й дати. Підстава: вікно виміру — грудень–лютий, а листопадового R вимір не дає за будь-якого каналу (аркуш [`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §2 «Найслабші ланки» і §7 «Межі аркуша»), тож тиждень затримки зʼїдає ≈ першу седмицю грудня, а не сезон; швидшого каналу не видно — CIK забирає грудень, а місцевий дистрибʼютор, до якого Onset переадресує запит, — найімовірніше той самий MERA (CIK назвав його дистрибʼютором HOBO для PL · SK · UA; це висновок, не підтвердження). Ціна: перша седмиця грудня без запису; найслабша ланка — строк MERA названо до замовлення, а не гарантовано. ⚖️ founder (нога HW.54).
>
> **⚖️ founder 2026-11-10 — «Так, MERA, котирування» на подання вище, дослівно.** ⊕ **Ціну подання занижено — виправлено ПІСЛЯ ратифікації (адверсар):** «до кінця листопада» MERA обіцяв лише за умови «якщо замовити зараз», а котирування → рішення → оплата стоять перед замовленням; навіть без них 30.11 + 5 робочих днів = 07.12, тобто перша седмиця грудня — найоптимістичніша межа, а не ціна, і до монтажу. Несучих відрізків `110`, що лежать цілком у 30.11–06.12, — 4 з 9 у кеші (`winter_pv_autonomy.json`, `measured_form_r.binding_stretches`; перераховано за кешем, не за звітом агента), ще чотири починаються 30.11–03.12 і тягнуться до 27.12, девʼятий — 10.11 → 20.01: перші чотири датою вимір не покриє, решту — частково. Висоту сонця тих днів дзеркально повторює перша декада січня (сонцестояння 21.12), тож геометрію R покриває січень, — це аргумент, не вимір: хмарність і сніг тих днів — ні (§7 аркуша виміру). І адреса підстави в поданні хибна: вікно грудень–лютий стоїть у §3 і §7 аркуша виміру, а §2 «Найслабші ланки» його не називає — її ланка (1) «Доставка до грудня» якраз і спрацювала. Висновок присуду не змінюється — швидшого каналу немає, тож «чекати» нічого не купує; founder-у названо виправлену ціну.
>
> **⊕ Desk 2026-11-12 — швидшого каналу зі складом у ЄС не знайдено (вебпошук і картки продавців у браузері; периметр — те, що віддав один пошуковий запит за моделлю, не ринок):** картка нідерландського продавця вимірювальної техніки показує нуль на складі й строк у тижнях; картка іспанського — строк у тижнях; ще один британський продавець показує залишок на картці, але позначка картки складу не означає (абзац CIK вище), а британські дистрибʼютори Onset, за відповіддю Tempcon, поза Великою Британією та Ірландією не постачають — саме цього продавця не питали. Українського дистрибʼютора HOBO пошук не дав — це межа приладу, не «немає». Тож ратифікований канал — MERA — лишається; нагадування йому — за [`rfq_registry`](rfq_registry.md) §3. ⊕ **Desk 2026-11-16 — prom.ua** (з ноги `00_07` HW.54, дослівно; межа — пошук на одному майданчику того дня): На prom.ua 2026-11-16 HOBO немає; за функцією там лише люксметр-логер Tenmars (міряє лк, а §2 аркуша вимагає Вт/м²) і метеосенсор SenseCAP на RS485 (потребує живлення й зовнішнього логера) — під вимоги [`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §2 не підходять. Важіль ціни — доставка, не прилад.
>
> **⚖️ founder 2026-11-10 — «Так, усі три» на варіант, дослівно:** «Tempcon і MERA паралельно + коротка подяка CIK; голос покупця — ФОП; замовлення — тому, хто першим підтвердить склад і доставку до кінця листопада». Голос покупця — той самий ФОП, що для CIK (⚖️ founder 2026-11-09: «так» на голос не переходить на нові листи автоматично — `legal-business` §Доменні правила #4 ⊕, тож він у варіанті). Решта — подання машини, не присуд: відправка того ж дня; подяка CIK обіцяє повернутись, якщо MERA не зможе вчасно (текст — блок нижче); гілка доставки на EU-адресу для пересилки (аркуш §2, ⚖️ founder 2026-10-27) не знята — листи другого раунду питають про доставку в Україну, але замовлення судиться за строком, не за маршрутом.

## 📤 Dispatch block (EN) — Tempcon email

> **Репо-нота (у лист НЕ йде).** «In stock» — картка Tempcon 2026-11-10 (переміряти в мить відправки); грудень–лютий — аркуш §3; питання 4 (батарея й курʼєр) — літієва батарея всередині приладу буває обмеженням авіадоставки, тому вона тут питанням, а не припущенням.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

**Subject line:** Enquiry: 1 × HOBO MX2309 from stock, courier delivery to Ukraine by the end of November

Dear Tempcon team,

I would like to buy **one HOBO MX2309** data logger (temperature, RH and solar radiation). It is for a winter field measurement of sunlight on the face of a tree trunk in Ukraine. The measurement runs from early December to the end of February, so I need the logger in Ukraine by the end of November.

Your product page shows the MX2309 in stock, and your site says you ship worldwide. This is an enquiry, not yet an order; inline answers in this email are fine.

1. **Stock.** Please confirm that one MX2309 can be dispatched from stock this week.
2. **Delivery to Ukraine.** Please give the total price including courier delivery to Ukraine, stating whether UK VAT applies to this export, the carrier and the expected delivery time.
3. **Buyer and payment.** The buyer would be my sole proprietorship registered in Ukraine (an individual entrepreneur). Do you accept such a customer, and which payment methods are open to a customer outside the UK?
4. **Battery.** Please confirm that the logger ships with its battery installed, and whether the battery restricts the courier service to Ukraine.

Thank you in advance.

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Dispatch block (EN) — MERA email

> **Репо-нота (у лист НЕ йде).** Хто перенаправив — у лист не йде (операційний факт третьої сторони, `legal-business` §Межі #3); наявність MX2309 у MERA не звірено — тому питання 1 відкрите з обох боків. Мова — англійська, відповідати можна польською чи українською.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

**Subject line:** Enquiry: 1 × HOBO MX2309 for a buyer in Ukraine — stock and delivery by the end of November

Dear MERA team,

I was referred to you as the HOBO distributor for Ukraine. I would like to buy **one HOBO MX2309** data logger (temperature, RH and solar radiation). It is for a winter field measurement of sunlight on the face of a tree trunk in Ukraine. The measurement runs from early December to the end of February, so I need the logger in Ukraine by the end of November.

This is an enquiry, not yet an order. Inline answers in this email are fine, in English, Polish or Ukrainian.

1. **Stock and delivery.** Do you have an MX2309 in stock? Please give the total price including delivery to Ukraine, the carrier and the expected delivery time — or, if it is not in stock, how long it would take.
2. **Buyer and payment.** The buyer would be my sole proprietorship registered in Ukraine (an individual entrepreneur). Do you accept such a customer, and which payment methods are open to it?
3. **Battery.** Please confirm that the logger ships with its battery installed.

Thank you in advance.

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Dispatch block (EN) — reply to CiK Solutions

> **Репо-нота (у лист НЕ йде).** Відповідь у треді CIK, лише технічному продавцеві, що відповів; тримає запасний канал теплим, нічого не замовляє.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[in the sent letter — name]`,

Thank you for the quick reply and for the referral. I will contact MERA first; if they cannot supply in time, I will come back to you for a quote.

Best regards,

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Dispatch block (EN) — reply to MERA (delivery address for the quote)

> **Репо-нота (у лист НЕ йде).** Відповідь у треді MERA, лише продавцеві, що відповів. Підстава — два присуди founder-а 2026-11-10 у §2a: умова адреси MERA спрацювала (абзац Tempcon) і строк MERA прийнято («Так, MERA, котирування»); «так» на сам лист — окремо, з адресою. Імʼя адресата — у Gmail, не в дереві. ⊕ **Надіслано 2026-11-10 17:55** на «так» founder-а на текст із даними доставки (одержувач, відділення, телефон — лише в листі) і одним реченням понад блок: якщо курʼєр не доставляє до відділення, просимо сказати — дамо вуличну адресу. Адреса доставки, імʼя одержувача й телефон вписуються лише в Gmail — у репо плейсхолдер (приватні дані). Котирування нічого не замовляє; рішення купувати — після ціни й строку. Відмова від MX2308 — наш аналіз §2, його можна назвати.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[salesperson's name — fill in before sending]`,

Thank you for the quick and clear answer. Please send a quote for 1 × HOBO MX2309 ordered right away, with courier delivery to Ukraine:

`[recipient name, delivery address and phone — fill in before sending]`

Please include the total price with transport, the payment terms and the expected delivery date to that address. The MX2308 does not fit this measurement: its sensor reads PAR, the visible band only, while we compare against full-spectrum solar radiation.

Best regards,

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Reminder block (EN) — MERA (the quote for the delivery address sent)

> **Репо-нота (у лист НЕ йде).** Відповідь у тому самому треді MERA, лише продавцеві, що відповів; імʼя адресата — у Gmail, не в дереві. Стан на 2026-11-14: після нашої адреси доставки котирування не надходило (скриньку й спам перечитано того дня). **⚖️ founder 2026-11-14 — «так» на дату й на текст, за рекомендацією:** слати в понеділок, першого робочого дня після присуду, раніше за сім робочих днів тиші правила комерційного листа ([`rfq_registry`](rfq_registry.md) §3; правило для решти листів не змінюється). **Підстава:** лист відповідає на прохання самого продавця (адреса для розрахунку транспорту), а не є холодним запитом, і кожен день без котирування зсуває замовлення, оплату й доставку вглиб грудня (ціна строку — §2a). **Ціна:** єдине нагадування витрачено на три робочі дні раніше; далі — лише запасний канал. **Найслабша ланка:** якщо продавець сам чекає відповіді про склад, нагадування нічого не прискорить. На мить запису — не надіслано [⊕ надіслано 2026-11-16 09:46 у треді MERA на «так» founder-а того ж дня; журнал надісланого — корпус памʼяті]. Блок нічого не замовляє; рішення купувати — після ціни й дати. Числа й обіцянки листа: «1 × HOBO MX2309», курʼєр в Україну, три пункти котирування — ті самі, що в блоці «reply to MERA» вище; «early December» — вікно виміру аркуша [`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §3.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[salesperson's name — fill in before sending]`,

A short follow-up on the quote for 1 × HOBO MX2309 with courier delivery to Ukraine — the delivery address is in my previous message below. Could you send it, with the total price including transport, the payment terms and the expected delivery date? The measurement starts in early December, so I would like to place the order as soon as the quote arrives.

If anything is missing on my side for the quote, please tell me.

Best regards,

`[sender's signature — fill in before sending]`

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Reply block (EN) — MERA after the quote (date · shipping · payment)

> **Репо-нота (у лист НЕ йде).** Котирування MERA прийшло 2026-11-16 10:28 (номер — у листі; ціни й суми — лише в Gmail, `legal-business` §Межі #3). Наш висновок: доставка DHL — понад дві третини ціни приладу; строк поданий без вибору — «кінець листопада або кінець грудня», а кінець грудня забирає грудень із вікна виміру ([`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §3); умов оплати документ не має, графу покупця не заповнено. Гілка доставки на EU-адресу для пересилки (аркуш §2, ⚖️ founder 2026-10-27) не знята — звідси п. 2: Нова Пошта має відділення у Варшаві й везе посилки до 30 кг в Україну від ≈ 5 днів (тарифи — переміряти в мить замовлення; що знайшов пошук, датоване 2022–2023). Блок нічого не замовляє; «так» founder-а — на текст. На мить запису — не надіслано [⊕ надіслано 2026-11-16 10:45 у треді MERA, лише продавцеві, на «так на рекомендацію» founder-а того ж дня; журнал надісланого — корпус памʼяті].

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[in the sent letter — name]`,

Thank you for the quote `[in the sent letter — their offer number]`. Before I order, three short questions:

1. **Delivery date.** The quote says end of November or end of December. If I order this week, which of the two applies to the MX2309, and when would it leave your warehouse?
2. **Shipping.** The DHL line is a large part of the total. Could you instead send the logger by a Polish domestic service to a forwarding address in Poland that I would give you (a Nova Post branch), from where it goes on to Ukraine? If yes, please give the price of the logger with that domestic delivery.
3. **Payment.** Which payment terms apply — for example prepayment by bank transfer from my sole proprietorship in Ukraine?

Best regards,
Oleksii Lukin

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

## 📤 Order block (EN) — MERA (order on the quote, DHL, prepayment)

> **Репо-нота (у лист НЕ йде).** Відповідь MERA 2026-11-16 10:54 (наш висновок — нога HW.54): строк дає виробник після замовлення, можливе відвантаження 23 листопада, далі — одна посилка на місяць; польська адреса — лише з експортним документом пересилки; оплата — лише передоплата. ⚖️ founder 2026-11-16 «Так» на подання й на цей текст. Реквізити ФОП — лише в Gmail (корпус памʼяті `user_fop_requisites`), податковий номер вписує founder сам — тому лист лежить чернеткою в треді, надсилає founder [⊕ надіслано 2026-11-16 11:43 у треді після того, як founder вписав номер; журнал надісланого — корпус памʼяті]. ⊕ **Тіло присуду 2026-11-16** — транскрипція, записана того дня в ногу `00_07` HW.54 (саме подання — чат сесії 2026-11-16), дослівно: «⚖️ founder 2026-11-16 — «Так» на подання: замовити за котируванням з доставкою DHL і передоплатою, щоб устигнути до відвантаження виробника 23 листопада; підстава — одна посилка виробника на місяць, а пропуск забирає грудень із вікна виміру; ціна — доставка понад дві третини ціни приладу плюс ввізні платежі в Україні; найслабша ланка — 23 листопада лише можливість, і тоді доставка купує січень–лютий; відкинуто — польська адреса з пересилкою (експортний документ або польський ПДВ) і відмова від сезону.» ⊕ **⚖️ founder 2026-11-20 — «MERA так, плачУ я»** на переоцінку машини того дня (питання founder-а дослівно: «і враховуючи ситуацію маю питання: чи варто все таки зараз купляти логер від MERA»; «ситуацію» машина прочитала як фокус кореня; написання «плачУ» звірено з чатом); подання дослівно (чат сесії 2026-11-20), суму з проформи прибрано за `legal-business` §Межі #3: «MERA — моя відповідь: так, купувати. Присуд 16.11 своїх підстав не втратив, а «ситуація» додає аргумент саме на його користь. Одна умова: якщо ця оплата не відсуває платежу кореня. Зараз такого платежу немає — рахунку за купони ще немає, цін лабораторії теж. · Чому, рамкою кореня. Це не крона, і саме тут легко помилитися. Desk-прохід 26.10 ([`01_03 §4`](../../01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md) ⊕, шапка скрипта `110`) лишив PV на куполі єдиним кандидатом живлення без витратних матеріалів — бо ферментна комірка в знайденій літературі живе дні–місяць, а нам треба 20–25 років. Тобто логер міряє обхідний шлях для першого засновку проєкту — живлення від ксилеми. І сезон лягає точно: відповідь купона реалістично прийде не раніше весни 2027: ферментний лист не надіслано, лабораторію не обрано, ГІП мовчить; якщо зміряти обхід цієї зими (грудень–лютий), обидві відповіді прийдуть разом; якщо пропустити — після «ні» від купона ми рік стоятимемо в «невідомо» щодо обходу, до зими 2027–28. А саме за цими названими подіями я маю судити, чи є в проєкту майбутнє. Без числа обходу умова «реальність сказала ні й обхідного шляху не лишилось» просто не судиться. · Ціна: […] за проформою (DHL — понад дві третини ціни приладу) плюс ввізні платежі в Україні, яких ми не оцінили. Плюс твої руки на монтаж і знімки в ранки зі свіжим снігом (ратифіковано 15.11). · Найслабша ланка — двір, не прилад. Розділ «Межі» аркуша чесно перелічує: «двір ≠ бір», будівля з трьох боків, сусідні сосни, еталон ERA5 замість відкритої опори. Тож R вийде порядком величини для ЦЬОГО двору. Сам по собі він не скаже валідних для лісу «так» чи «ні» про PV на куполі — лише замінить у `110` припущене пропускання пологу виміряним числом, якого не дала жодна первинка. Друга ланка: 23.11 у виробника — лише можливість; не встигне — доставка купує січень–лютий. · Найсильніший контраргумент. Якщо похибку R задає двір, а не сенсор, то за точність MX2309 ми переплачуємо. Дешевший український логер навіть устиг би до грудня. Я його відкидаю з двох причин: 27.10 ти ратифікував саме кремнієвий піранометр і відкинув PAR через спектр — ця підстава стоїть; несиліконовий сенсор під пологом додав би другу невідому (зсув у ближній ІЧ, знак і розмір не оцінено) до першої. · На «так» платиш ти, гроші рухаєш лише ти. Я на твоє слово записую оплату в реєстр і ногу HW.54 і до приїзду готую чекліст монтажу: тримач, схил, сектор будинку. На «ні» — короткий лист MERA на твоє «так» і переприсуд у HW.54 з ціною відмови вголос: обхід без виміру до зими 2027–28.» 2026-11-19, founder: «LEX INTELS зараз не треба, за них і MERA я сам напишу як треба буде»; звідси — машинне — MERA машина не нагадує й не пише.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[in the sent letter — name]`,

Thank you. We would like to order 1 × HOBO MX2309 under your offer `[in the sent letter — their offer number]`, with DHL delivery to the address in my earlier message, on prepayment. Please send a proforma invoice made out to my sole proprietorship (details below), and place the order with the producer as soon as the payment arrives, so that it can catch the shipment of 23 November if possible.

Buyer: `[FOP name and registration address — fill in before sending]`
Tax ID (RNOKPP): `[filled in by the founder]`

Best regards,
Oleksii Lukin

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

---

## 📤 Withdrawal block (EN) — MERA (we are withdrawing the order)

> **Репо-нота (у лист НЕ йде).** ⚖️ **Founder 2026-11-22: «не беремо»** — на питання «якщо MERA відповідь напишуть, то логер вже нам не треба?» і подання машини «ні, не треба»; знімає «MERA так, плачУ я» (2026-11-20, блок замовлення вище). **Підстава (з подання):** логер замовляли, щоб зміряти зимове світло на стовбурі під сонячну комірку, а 2026-11-22 первинний елемент став легальним джерелом живлення вузла, PV — можливим доповненням ([`01_03 §4`](../../01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md), П2). **Ціна (з подання):** вимір можливий лише взимку, тож гілка сонячної підзарядки, якщо до неї повернемось, чекає наступної зими. Проформу не оплачуємо — без оплати MERA не відвантажує; текст нижче — на випадок, якщо вони відповідять на наше питання про доставку; відправка — на «так» founder-а на цей текст. ⊕ **Надіслано 2026-11-23 09:56** у треді замовлення, на «так» founder-а, з поправкою дня (MERA того ранку вже відповіла на питання про маршрут — журнал надісланого, корпус памʼяті); далі нічого не слати, відповідь лише прочитати. Стан — [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear `[in the sent letter — name]`,

Thank you for your help and for the proforma. Our plans have changed and we will not proceed with this order, so please cancel it and disregard the proforma and my question about the delivery route. I am sorry for the trouble.

Best regards,
Oleksii Lukin

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

---

## 3. Cross-references

| Ресурс | Що там |
|---|---|
| [`stem_face_winter_light`](../ebfc/stem_face_winter_light.md) §2 | вимоги, обраний прилад і його склад, канал, монтаж, найслабші ланки |
| [`01_03 §4`](../../01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md) | ⚖️ Р3(б)(4) і звуження складу — навіщо міряти світло на грані |
| [`rfq_registry`](rfq_registry.md) §1 · §3 | рядок аркуша · драбина покупця й правило нагадування |
| [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54 | стан ноги замовлення |
