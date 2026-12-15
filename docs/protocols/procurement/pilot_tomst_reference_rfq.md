# Референс пілота «перший польовий свідок» — запит котирування TOMST (Point Dendrometer × 1 + TMD adapter × 1)

> RFQ-аркуш, **не канон** · ⏳ Станом на 2026-11-27 · **надіслано 2026-12-05** (версія з п. 1 (a) ⊥ (b); стан треду — таблиця тредів корпусу памʼяті, ключ `HW.54/виробник-3`) · **відповідь — 2026-12-07; канал (a), делеговано** (§0 п. 3 ⊕; підтвердження — «Order block (EN)») · **відвантажено й оплачено 2026-12-08** · стан — [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54 (нога «склад пілота — відповідь TOMST → замовлення») · предмет — присуд складу пілота, п. (3) «TOMST + адаптер» і дописка «TOMST на той самий домашній стенд» ([`01_03 §4`](../../01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md) ⊕ «П3 — склад пілота»), тут не переказується · адресат — TOMST s.r.o. (Прага), `tomst@tomst.com` — видимий текст сторінки Contact («Email: tomst@tomst.com») і Price list («For quotations and orders, write to tomst@tomst.com»), звірено 2026-11-27 на сторінках регіону EU; read-only адверсар того ж дня відкрив і регіон Global (`tomst.com/price-list/`: «Region: Global», той самий прайс і той самий рядок про котирування); статус юрособи (IČO 27139140) у реєстрі ARES не звірено — через корпоративний проксі реєстр віддав сторінку замість даних, звірити в день відправки. ⊕ 2026-12-05 (день відправки): ARES через проксі знову відмовив («The request is blocked»); Veřejný rejstřík (or.justice.cz) за IČO з фільтром «лише чинні» дав 1 субʼєкт — TOMST s.r.o., спис. знак C 99233, Міський суд у Празі.

## 0. Як користуватись

1. **Це запит котирування, не замовлення.** Замовлення й оплата — 👤 founder після відповіді; лист нічого не купує.
2. **Що закрито сайтом TOMST до тексту** (сторінки `tomst.com/eu/…` і два PDF виробника, прочитані текстом 2026-11-27 — правило `legal-business` §Доменні правила #14):
   - прайс «TOMST dataloggers price list 2026 EUR»: Point Dendrometer — €107, TMD adapter — €49 з приміткою «May be complementary as a hardware bonus; please refer to your quotation for details»; «For shipments outside the EU, the total price will be itemized on the invoice for administrative and customs purposes»; «Valid from January 12th, 2026, price without VAT». Ціни збіглися з присудом (3) і ринковим сканом;
   - сторінка продукту: «Request a quotation and we will reply with the details, including shipping to your country. No prepayment is required.» — тож лист не питає, ЧИ можлива доставка в Україну, а просить її ціну; «Stays on the tree outdoors through every season» — питання про мороз лист не ставить;
   - форма котирування на сайті вимагає імʼя, email, індекс і країну, а поля організації й VAT — необовʼязкові: форма не вимагає організації (висновок «продає фізособі» — наш, не слова виробника), тож голос покупця — щабель 1 драбини [`rfq_registry`](rfq_registry.md) §3 (founder особисто), ФОП — запасним реченням. Форму не обрано: канал — email, бо тред лишає запис домовленого, а сайт сам називає email для котирувань і замовлень;
   - Installation Guide (PDF виробника): монтаж на гвинт у стовбурі — свердло 5 мм, отвір «a minimum depth of 40 mm»; на місці приладу знімають лише зовнішню мертву кору. Це вхід прохання власникові сосни ([`pilot_tree_owner_request`](../outreach/pilot_tree_owner_request.md)), не цього листа.
3. **Що лишилось питанням і чому.** Сума з доставкою, перевізник і строк — знає лише виробник. Пересилку через адресу в ЄС лист питає другим варіантом пункту 1 — ⚖️ founder 2026-12-05, дослівно: «за оце Total with delivery to Ukraine - може враховувати наш досвід покупок з Європи на нову пошту», потім «так» на діф пункту 1 (подання машини: прямий курʼєр в Україну — без ПДВ ЄС, але ціни не знаємо; через адресу пересилки Нової Пошти в ЄС — ПДВ ЄС плюс пересилка, тож порівнює лише котирування, і одним листом ми не витрачаємо другого обміну). Застереження, що лишаються (машинне): у прецеденті MERA польську адресу продавець прийняв лише з експортним документом пересилки ([`ebfc_stem_light_logger_rfq`](ebfc_stem_light_logger_rfq.md), репо-нота «Order block (EN) — MERA»), а прайс TOMST — без ПДВ, тож варіант (b) несе ПДВ ЄС. Чи стосується «no prepayment» покупця поза ЄС і які способи оплати — сайт не каже. Адаптер «бонусом» — прайс сам відсилає до котирування. Гвинт і гайки в комплекті — посібник монтажу їх уживає, але переліку комплекту на сторінках не знайдено: проханням підтвердити. Посібник монтажу каже «You can also use the Lolly Manager to check the current preload value» — тобто поточне значення якийсь застосунок виробника показує; чи показує його TOMST Lolly для Android — сайт не каже, а від цього залежить тривалість кроку 5 домашнього стенда (§1, рядок 5). ⊕ **2026-12-07 — відповідь виробника отримано** (стан треду — таблиця тредів корпусу памʼяті, ключ `HW.54/виробник-3`): суму дано лише для (a), для (b) — порада без ціни; комплект підтверджено (гвинт і гайки — з приладом, адаптер бонусом лише в більшому замовленні); передоплати немає, рахунок — після відвантаження; п. 4 — так, поточний показ Lolly для Android показує наживо (крок 5 [`ktr_home_stand_sheet`](../hardware/ktr_home_stand_sheet.md) ⊕); суми — реєстр витрат корпусу памʼяті (`legal-business` §Межі #3). ⊕ ⚖️ **2026-12-07 — канал (a), пряма доставка курʼєром в Україну: ДЕЛЕГОВАНО** (founder, дослівно: «вибір каналу сам зробиш»). *Рішення:* (a) за котируванням; ввізні платежі — на отримувачеві. *Підстава:* обидва шляхи закінчуються тим самим імпортом в Україну тією самою фізособою, тож український режим, хоч би який він на день замовлення, лягає на них однаково; (b) додає до нього ПДВ ЄС на товар (прайс — без ПДВ), пересилку й ризик прецеденту MERA (адресу в ЄС продавець прийняв лише з експортним документом), а ціни (b) немає — її коштував би ще один обмін листами. *Ціна:* ввізні платежі на отримувачеві, і їхній розмір первинкою не звірено — п. 4 нижче: вторинні джерела 2026-12-07 сходяться на порозі мита €150 і розходяться, чи звільнено від ПДВ посилки до нього, а дві позиції за прайсом — €156; можливий збір перевізника за митне оформлення; строк розмитнення виробник не гарантує. *Найслабша ланка:* збір і строк розмитнення курʼєра в Україні невідомі — саме там (a) може програти (b), де розмитнення веде Нова Пошта. Текст підтвердження — «Order block (EN)» нижче; спосіб оплати — founder (§2).
4. **Не питання до виробника:**
   - **мито** — дім митниці України; чинний поріг для посилок фізособі звірити в день замовлення первинкою, не з памʼяті (дві позиції за прайсом — €156 без доставки); ⊕ ⚖️ **2026-12-09 — розмитнення: «Сам, М-16 (Recommended)»** (founder, закритим списком у чаті; друга опція — «Брокер ТНТ»; «Recommended» — рекомендація машини). Текст опції дослівно: «Ти подаєш декларацію М-16 у «Єдиному вікні» через КЕП/Дія.Підпис, сплачуєш податок і шлеш декларацію на info.ccl.ua@fedex.com. Скани паспорта поштою не ходять, брокеру не платиш. Я готую покроковий план і чернетку листа FedEx.» Підстава повідомлення — вартість понад €150 (вони цитують МКУ ст. 234); стан і кроки — `00_07` HW.54, нога «відповідь TOMST → замовлення». ⊕ **2026-12-14 — застосовано: М-16 подано й митні платежі сплачено** (підпис — файловим КЕП; Дія.Підпис через QR не спрацював: раз — вихід із кабінету посеред підпису, раз — «Помилка ідентифікації або перевірки підпису: Невірний підпис»; кабінет знайшов посилку за номером і телефоном, не за email). Того ж дня — два присуди founder-а закритим списком у чаті; обидва питання — з рекомендацією машини, першу founder взяв, другу — ні: ⚖️ **код УКТЗЕД — «9026 80 20 00 (Recommended)»** (і в ту саму чернетку — маса 0.5 кг з даних оператора, без подання): підстава (з питання машини) — в інвойсі продавця стоїть «HS902680», а довідник порталу ділить 9026 80 на 9026 80 20 00 «електронні» й 9026 80 80 00 «інші»; дендрометр — електронний (датчик плюс логер); ціна — нуль у сумі, бо мито портал нарахував за ставкою 10 % ще без коду; найслабша ланка — позиція 9026 описує прилади для рідин і газів, тож митник теоретично може оскаржити її на користь 9031; ⚖️ **вартість — «Подаю як є — 212 EUR»** (друга опція — «Спершу перевір закон (Recommended)»; рекомендацію founder не взяв): декларується вся сума інвойсу — товар разом із доставкою й комісією за картку, як її передав оператор; підстава (з питання машини) — повна сума інвойсу не є заниженням, а зменшена без первинки ризикує відмовою чи затримкою; ціна — можлива переплата, якщо доставка й комісія до фактурної вартості для порогу €150 не входять (оцінка — корпус памʼяті); відкрите питання, первинку не читано: чи входять вони у вартість для порогу (ст. 374 МКУ — швидкий пошук не розсудив). Після подання ТНТ листом про розміщення вантажу в зоні митного контролю попросив повідомити, коли оформлення завершиться (інакше — повернення); відповідь надіслано того ж вечора. Номер декларації, суми й хід — таблиця тредів корпусу памʼяті, ключ `HW.54/перевізник-1`. ⊕ **2026-12-15 — застосування завершено:** М-16 митниця оформила (статус «Оформлено» в кабінеті), і оформлену декларацію надіслано ТНТ на «так» founder-а — знімком картки без особистих даних, бо PDF оформленої М-16 кабінет не віддає; лишилось отримати посилку (`00_07` HW.54, нога «відповідь TOMST → замовлення»).
   - **чим зчитувати прилад** — сторінка Software: TOMST Lolly — Android 9+ через TMD adapter (USB-C), позначено «Recommended»; версії для Windows і macOS — «Coming soon»; «Old Lolly is at the end of its life … It will stop working with the new datalogger firmware, which we plan to release at the start of 2027»; про режим Experiment (1 хв): «no longer available in the Android app. Use Old Lolly on Windows if you need it». Тож зчитувач — Android-пристрій (Android 9+) із USB-C; Old Lolly — лише як цитата вище: «end of its life … no longer supported», умова його кінця — прошивка конкретного приладу, а з якою прошивкою прийде прилад і чи не оновить її перший же сеанс застосунку для Android («Check and update datalogger and TMD firmware»), сайт не каже. Android-пристрій є (founder 2026-12-01, дослівно: «Android-пристрій є»; нога купівлі [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54), тож питання про дату десктопної версії в лист не додається; пристрій founder-а — Android 17 із USB-C (його слова того ж дня), тож вимога «Android 9+» виконана (📌 машинне: адаптер TMD працює через USB-OTG host — перевірити першим підключенням).
5. **Входи інших ніг, знайдені в посібнику** (машинне прочитання, не присуд): «If possible, avoid installing the Dendrometer on the side of the tree that receives the most sunlight throughout the day» · «Be wary of placing the Dendrometer close to or below any disrupted resin ducts» — для сосни порушеними ходами можуть стати й отвір нашого Ti-стрижня, і гвинт самого TOMST; відстань і взаємне положення приладів задає креслення рами, не цей аркуш ([`pilot_frame_sheet`](../hardware/pilot_frame_sheet.md) §2, рядок «TOMST»); «Check the Dendrometer regularly, at least once a year, or more frequently for fast-growing trees». Нога — монтаж [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54; розкладка обох приладів — креслення рами (посилання вище).

## 1. Звідки кожен пункт листа — і що з нього свідомо прибрано

| Пункт | Звідки | Свідомо НЕМАЄ |
|---|---|---|
| Абзац 1 (що й навіщо) | присуд (3) і дописка «TOMST на той самий домашній стенд»; строк — нога монтажу («ціль — до весняного старту росту») | назва проєкту, наш логер і датчик, недооцінка росту TOMST у звіті AMC — вендорові вони не потрібні |
| Абзац 2 (що вже прочитали) | §0 п. 2 цього аркуша | — |
| 1. Сума з доставкою | сторінка продукту («including shipping to your country»); варіант (b) — адреса пересилки в ЄС, ⚖️ founder 2026-12-05 (§0 п. 3) | місто й індекс — плейсхолдер; у Gmail їх вписує машина на пряме «заповнюй» founder-а (2026-12-05), одержувача й телефону в листі немає; адреси пересилки — теж (її дасть founder, якщо обере (b)) |
| 2. Покупець і оплата | драбина [`rfq_registry`](rfq_registry.md) §3 (щабель 1, ФОП — щабель 2); «No prepayment is required» | реквізити — лише в рахунку, не в листі |
| 3. Комплект | прайс (адаптер «may be complementary»); посібник монтажу (гвинт і гайки) | — |
| 4. Перевірка вдома | дописка «TOMST на той самий домашній стенд» (присуд складу) і крок 5 [`ktr_home_stand_sheet`](../hardware/ktr_home_stand_sheet.md); посібник: «You can also use the Lolly Manager to check the current preload value»; чи вміє це TOMST Lolly для Android — сайт не каже | підсилення, AMC, наш датчик — лише «step by step» проти мікрометричної головки |

Немає також: питання про мороз (сторінка продукту), ПДВ для доставки в Україну (рахунок поза ЄС розписує сам виробник — прайс; ПДВ питає лише варіант (b) п. 1), питання про Old Lolly (§0 п. 4), трекер-ID, канон-рефів, дат і гліфів (`copy_region_check`).

## 2. Dispatch checklist

- [x] ⚖️ «так» founder-а на текст і на голос покупця (founder 2026-12-05, дослівно: «так на обидва»; щабель 1, ФОП — запасним реченням), на діф пункту 1 («так», §0 п. 3); відповідь на §0 п. 4 — «Android-пристрій є» (2026-12-01); прайс і цитати сторінки продукту переміряно 2026-12-05 — збіглися; пункт 4 лишився питанням — документація TOMST (Installation Guide, сторінка Software, FAQ) не каже, чи Lolly для Android показує поточний показ
- [x] відправка з особистої скриньки ([`rfq_registry`](rfq_registry.md) §3, «Відправник листів») — надіслано 2026-12-05 машиною на слово founder-а «складай чернетку, заповнюй і відсилай коли готове буде»; місто й індекс у п. 1 вписала машина; тіло — `scripts/letter_body.rb`, звірки за `legal-business` §Доменні правила #13; адверсар на відрендерене тіло — дослівність повна; одне нагадування — за правилом там же, дата — таблиця тредів
- [x] 👤 після відповіді — замовлення; ціни й суми з відповіді в дерево не йдуть (`legal-business` §Межі #3), лише висновок про канал і строк. ⊕ 2026-12-07: відповідь є, канал — (a), делеговано (§0 п. 3 ⊕); лишилось два рядки нижче. ⊕ 2026-12-08: замовлення підтверджено й прийнято (відвантаження — за 1–2 робочі дні); лишилось — оплата карткою за посиланням із рахунку після відвантаження й звірка, що рахунок виписано на покупця. ⊕ 2026-12-08 (вечір): відвантажено того ж дня (трек — таблиця тредів корпусу памʼяті); рахунок виписано на покупця-фізособу з адресою доставки, як просив лист, і його сума збігається з котируванням разом із 3 % за картку; оплачено founder-ом карткою за посиланням того ж вечора — нога закрита; доставку виробник 2026-12-07 називав «кілька днів», строк розмитнення — не гарантує; отримання посилки (мито й ПДВ при ввезенні — на отримувачеві) — нога [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54 «відповідь TOMST → замовлення»
- [x] ⚖️ спосіб оплати — картка за посиланням виробника з його надбавкою (founder 2026-12-07, «Картка за посиланням (Recommended)» — на закритий список із переказом; підстава подання — найпростіше для фізособи з України, прецедент оплати карткою в чеській Mouser EU 2026-12-05; найслабша ланка — комісію SWIFT-переказу його банку не порівнювали); у «Order block» — без числа надбавки
- [x] 👤 «так» founder-а на текст «Order block (EN)» → відправка відповіддю в тому самому треді (⊕ 2026-12-07: «так» дано — «Так на текст (Recommended)»; заповнений текст машина дала в чаті, бо браузерний канал не підключений, — відправляє founder; ⊕ 2026-12-08: надіслано машиною через Chrome на слово founder-а «Шли (Recommended)» — закритий список із сумою; звірка — хеш тексту поля ≡ еталону, `legal-business` §Доменні правила #13; TOMST прийняв того ж дня); ПІБ, адресу доставки й рахунку та телефон вписує в лист машина лише на це «так» (у дерево — ні; курʼєр у відділення НП не возить — адреса реєстрації, слово founder-а 2026-11-16 у корпусі памʼяті); РНОКПП, якщо його попросить митний брокер перевізника, вписує founder сам

---

## 📤 Dispatch block (EN) — TOMST email

> **Репо-нота (у лист НЕ йде).** Несе дзеркала: €107 і €49 без ПДВ, «may be complementary», «including shipping to your country», «No prepayment is required» — прайс і сторінка продукту (§0 п. 2), переміряти в день відправки. Мова — англійська: сайт виробника має EN-версію. Підпис — за правилом відправника [`rfq_registry`](rfq_registry.md) §3.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

**Subject line:** Quotation request: 1 × Point Dendrometer and 1 × TMD adapter, delivery to Ukraine

Dear TOMST team,

I would like to buy **one Point Dendrometer** and **one TMD adapter**. The dendrometer will be the reference instrument on a single pine tree in Ukraine: I plan to test it at home this winter and install it on the tree before the growing season starts in spring.

Your 2026 price list gives €107 for the Point Dendrometer and €49 for the TMD adapter, without VAT, and says the adapter may come as a hardware bonus. Your product page says that a quotation includes shipping to my country and that no prepayment is required. This is a quotation request, not yet an order; inline answers in this email are fine.

1. **Total with delivery.** Please quote the total for both items (a) with delivery to `[delivery city and postal code — fill in before sending]`, Ukraine, with the carrier and the expected delivery time, and (b) with delivery to a parcel-forwarding address in the EU (Poland or Germany, whichever is simpler for you) that I use for shipments to Ukraine, including VAT. I will choose whichever works out cheaper overall.
2. **Buyer and payment.** The buyer would be me personally, a private individual in Ukraine; if you prefer a business customer, I can buy through my sole proprietorship registered in Ukraine. Does "no prepayment" also apply to a buyer outside the EU, and which payment methods do you accept?
3. **What is in the box.** Please confirm that the dendrometer ships with its mounting screw and nuts, and show in the quotation whether the TMD adapter comes as the hardware bonus your price list mentions.
4. **Checking it at home.** Before installing it, I want to check the dendrometer against a micrometer head at home, step by step. Your installation guide says that Lolly Manager can show the current preload value. Can TOMST Lolly for Android show the current reading live?

Thank you in advance.

Best regards,
Oleksii Lukin

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

---

## 📤 Order block (EN) — TOMST, підтвердження замовлення

> **Репо-нота (у лист НЕ йде).** Відповідь у тому самому треді на котирування виробника. Канал — (a), делеговано (§0 п. 3 ⊕). Чисел із котирування в регіоні немає свідомо (`legal-business` §Доменні правила #4 ⊕): лист погоджується з котируванням, суми — реєстр витрат корпусу памʼяті. Шапка котирування виробника називає ІНШОГО замовника — тому перший пункт листа просить перевиписати котирування й рахунок на покупця: митні документи мусять збігатися з одержувачем. Слоти в квадратних дужках заповнює машина на «так» founder-а (§2), слот оплати — його вибір; у дерево вони не йдуть. Підпис — за правилом відправника [`rfq_registry`](rfq_registry.md) §3.

**⬇️ КОПІЮВАТИ ВІД ЦЬОГО РЯДКА.** Усе вище — репо-шар, у лист він НЕ йде.

Dear Alex,

Thank you for the quotation and for answering every question.

I agree with the quoted price and would like to place the order: one Point Dendrometer and one TMD adapter, shipped by FedEx International Priority to Ukraine. I understand the DAP terms: any import duties and taxes in Ukraine are mine to pay.

One correction first: the quotation is headed with another customer's name. Please issue the quotation and the invoice in my name, as a private individual, so that the customs papers match the recipient.

Order details:

- Delivery address: `[recipient name, street, apartment, postal code, Cherkasy, Ukraine — fill in before sending]`
- Billing address: the same as the delivery address
- Phone for delivery: `[phone — fill in before sending]`
- Payment: by card via your online payment link; I accept the card payment fee

Please send me the FedEx tracking number once the order is dispatched.

Thank you also for confirming that TOMST Lolly for Android shows the current reading live — that settles how I will check the dendrometer at home.

Best regards,
Oleksii Lukin

**⬆️ КІНЕЦЬ ТЕКСТУ ЛИСТА.** Нижче знову репо-шар.

---

## Cross-references

- Присуд складу пілота — [`01_03 §4`](../../01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md) ⊕ «П3 — склад пілота»; стан і ноги — [`00_07`](../../00_07_Action_Plan_Tracker.md) HW.54.
- Домашній стенд, на якому TOMST звіряють з індикатором 1МИГЦ (головка лише тисне щуп), — [`ktr_home_stand_sheet`](../hardware/ktr_home_stand_sheet.md).
- Ринкові числа TOMST (рівні джерел) — [`dendrometer_market_scan`](../business/dendrometer_market_scan.md).
- Прохання власникові сосни (два отвори — гвинт TOMST і Ti-стрижень) — [`pilot_tree_owner_request`](../outreach/pilot_tree_owner_request.md).
