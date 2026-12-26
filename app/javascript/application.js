// SPDX-License-Identifier: AGPL-3.0-or-later
// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import { Turbo, cable } from "@hotwired/turbo-rails"
import "controllers"

// Контрол із `data-autosubmit` надсилає свою форму, щойно вибір змінився (перемикач мови).
// Слухач тут, а не `onchange` у розмітці: CSP пускає inline-код лише з nonce, а
// атрибут-обробник його мати не може — під CSP_ENFORCE він мовчки перестає працювати.
document.addEventListener("change", (event) => {
  if (event.target.matches("[data-autosubmit]")) event.target.form.requestSubmit()
})

// Файли, більші за одне збереження, спиняє сам браузер, до відправлення: край перед застосунком їх не пропустить, і
// форма пропала б разом з уведеним. Межа й слова — у розмітці поля.
document.addEventListener("change", ({ target }) => {
  if (!target.matches("[data-max-bytes]")) return

  const bytes = Array.from(target.files).reduce((sum, file) => sum + file.size, 0)
  target.setCustomValidity(bytes > target.dataset.maxBytes ? target.dataset.tooLarge : "")
})

// Слова, яких сервер сказати не може: він про обрив не знає. Текст і тон готує він (`FlashMessages`), тут — показ.
// Не тимчасовий: таке Turbo прибирає ще й на початку перечитування, тож слово про те, що одразу впало, зникло б за кадр.
// Слово про натискання перечитування не змиває зовсім (`lasts`): відповіді на нього в перечитаній сторінці немає.
let notice
function say(template, lasts = false) {
  notice?.remove()
  notice = document.getElementById(template).content.firstElementChild.cloneNode(true)
  notice.removeAttribute("data-turbo-temporary")
  if (lasts) notice.addEventListener("turbo:before-morph-element", (event) => event.preventDefault())
  document.getElementById("flash_assertive").append(notice)
}

// Turbo тримає одну форму на сторінку чи фрейм: друга скасовує запит першої, а сторінка, яку принесла відповідь першої, —
// запит другої, і та дія пропадає без слова. Тож доки відповідь першої не на екрані, другої не пускаємо — разом із її
// запитанням «точно?», бо скасовує вже саме натискання. «Стоп» актуатора не чекає нікого [ARCH.58], крім іншого «Стопа», на
// який ще не відповіли: той пропав би так само.
const STOP = "[action*='action_payload=STOP']"
let flying // надсилання, чия відповідь ще не на екрані
let held = false // слово про спинену дію їде й на сторінку, яку принесе відповідь першої

document.addEventListener("submit", (event) => {
  const first = flying?.formElement
  if (!first?.isConnected) return // нічого не летить, або ту сторінку вже покинули
  if (event.target.matches(STOP) && (!first.matches(STOP) || flying.result?.success)) return

  event.preventDefault()
  held ||= event.submitter !== flying.submitter // на сторінці, яку принесе та сама кнопка, повторювати нічого
  say("submission_held", true)
}, true)

// Відповів не застосунок, а край перед ним: проксі не дочекався сервера або ліміт запитів чи бан адреси просить
// повторити згодом (`Retry-After`). Сторінка там чужа — Turbo на неї міняє нашу або перезавантажує її, і введене зникає.
function edgeAnswer(response) {
  if (response?.statusCode > 500) return "submission_lost"
  if (response?.header("Retry-After")) return "submission_refused"
}

document.addEventListener("turbo:before-fetch-response", (event) => {
  if (event.target.matches("form") && edgeAnswer(event.detail.fetchResponse)) event.preventDefault()
})

// Turbo судить відповідь за заголовками, а звʼязок рветься й посеред тіла — на слабкому каналі якраз тоді. Такого обриву
// він не помічає зовсім, тож тіла чекаємо самі. Скасований запит (`AbortError`) — не обрив.
const brokenOff = (response) => response?.responseHTML.then(() => false, ({ name }) => name !== "AbortError")

// Запит форми не дійшов або відповідь обірвалась: Turbo щонайбільше пише в консоль і знову вмикає кнопку, тож людина
// йшла, вважаючи дію виконаною, або тиснула наосліп. Знімає цю плашку наступна форма або відхід зі сторінки.
// ⛔ Не `turbo:fetch-request-error`: та подія летить і на передзавантаження посилання під курсором.
document.addEventListener("turbo:submit-end", async ({ detail: { formSubmission, error, fetchResponse } }) => {
  const unanswered = error || await brokenOff(fetchResponse) ? "submission_lost" : edgeAnswer(fetchResponse)
  if (formSubmission === flying) flying = null
  if (unanswered) say(unanswered, true)
  else if (behind) catchUp()
})

// На дію у фреймі сервер буває відповідає сторінкою без нього — протухла сесія, застаріла форма, 500.
// Turbo стирав вміст фрейма й писав «Content missing»; показуємо саму сторінку. А про фрейм, що вантажиться
// сам (`loading`), ніхто не просив: відкритої сторінки він забирати не сміє, тож про нього лише кажемо. Не забирає її й
// фрейм сторінки, яку вже покинули: його немає, і подія летить на корінь.
document.addEventListener("turbo:frame-missing", (event) => {
  if (event.target.hasAttribute("loading")) return refreshLost(event)

  event.preventDefault()
  if (event.target.matches("turbo-frame")) event.detail.visit(event.detail.response)
})

// А завантажився — і далі в ньому тисне людина (гортання хроніки), тож мітку знімаємо. Другого запиту це
// не робить: фрейм уже `complete`.
document.addEventListener("turbo:frame-load", ({ target }) => target.removeAttribute("loading"))

// ── Жива сторінка доганяє пропущене ─────────────────────────────────────────────────────────────────────────────
// Сигнал «перечитай себе» чує лише той, хто слухає саме зараз, і вдруге його не каже ніхто: Solid Cable приєднує
// підписку до останнього повідомлення, «Назад» вертає сторінку з кешу, а сигнал посеред завантаження Turbo відкидає.
// Тож сторінка памʼятає, що могла відстати, і перечитує себе, щойно вільна. Стеля: сторінці, про яку питали щойно, перше
// підключення довіряє — тривога цих кількох секунд, між її збиранням і підпискою, чекає наступного сигналу.
let behind = false
let visiting = false
let asked = performance.timeOrigin // коли про сторінку питали сервера

const listens = () => document.querySelector("turbo-cable-stream-source")

// Лише там, де сервер уміє віддати сторінку наново цілком (`catch_up` на її стрімі): стрічки телеметрії й смуги OTA
// він не памʼятає, а введене у форму морф стер би.
const catchesUp = () => document.querySelector("turbo-cable-stream-source[catch_up]")

function catchUp() {
  if (!catchesUp()) return false

  Turbo.renderStreamMessage('<turbo-stream action="refresh"></turbo-stream>')
  return true
}

// У пожежу сигнали йдуть пачкою, і за кожним перечитував би себе кожен екран контори — а сервер у цю мить розбирає кадри й
// накази сирен. Тож поспіль — щонайбільше три рази, далі чекаємо, доки перше з них постаріє; у кожного екрана свій строк,
// щоб не били разом. Схованої вкладки не бачить ніхто: наздожене, щойно на неї глянуть. А «Назад» натискає людина, а не
// сигнал: перечитування сторінки, взятої з кешу, не чекає й до трьох не лічиться.
let allowed = 3
let cached = false
function rest() {
  const taken = cached ? 0 : 1
  allowed -= taken
  setTimeout(() => {
    allowed += taken
    if (behind) catchUp()
  }, 15000 + Math.random() * 3000)
}

document.addEventListener("turbo:before-stream-render", (event) => {
  if (event.detail.newStream.action !== "refresh" || !catchesUp()) return // не наздожене, то й відкладати не можна

  const later = document.hidden || (allowed < 1 && !cached)
  behind ||= visiting || later
  if (later) event.preventDefault()
})

document.addEventListener("visibilitychange", () => { if (!document.hidden && behind) catchUp() })

// Запит самої сторінки: принесе все, що сталося до нього. Відповідь, узята з передзавантаження під курсором
// (`fetchRequest`), старша: про неї питали тоді, а не тепер, тож вона нічого не наздоганяє.
document.addEventListener("turbo:before-fetch-request", ({ target, detail: { fetchRequest } }) => {
  if (fetchRequest) return

  asked = Date.now()
  if (target === document.documentElement) behind = false
})

document.addEventListener("turbo:visit", () => {
  visiting = true
  const { isPageRefresh, response } = Turbo.navigator.currentVisit
  if (!isPageRefresh) notice?.remove()
  else if (!response) rest() // відповідь форми сторінку вже принесла
  held &&= !!response // людина пішла сама, а не за відповіддю форми: повторювати там нічого
})

document.addEventListener("turbo:load", ({ detail: { timing } }) => {
  visiting = false
  if (held) say("submission_held", true)
  // Сервера не питали: «Назад» узяв знімок Turbo, а вкладку, яку телефон вивантажив із памʼяті, браузер — зі свого диска.
  cached = timing.visitStart ? !timing.requestStart : !performance.getEntriesByType("navigation")[0].transferSize
  behind ||= cached
  if (behind) catchUp()
  // Закритий назавжди сокет сам не встане. Та Turbo кличе сюди й після перечитування, що впало: імена на сторінці старі.
  if (!listens() || Turbo.navigator.currentVisit?.state === "failed") return
  cable.getConsumer().then((consumer) => consumer.ensureActiveConnection())
})

// Перечитування й форма обривають одне одного: Turbo скасовує запит, що летить, і людина не дізнається, чи її дія
// відбулась. Форма важливіша, перечитування чекає її кінця; обірване — нею чи її відповіддю — доганяємо.
document.addEventListener("turbo:submit-start", ({ detail: { formSubmission } }) => {
  if (flying?.result?.success) flying.fetchRequest.cancel() // її сторінка, доїхавши, скасувала б цю форму
  flying = formSubmission
  held = false
  notice?.remove()
  behind ||= visiting
})

document.addEventListener("turbo:before-visit", (event) => {
  behind ||= visiting
  if (!flying?.formElement.isConnected || flying.result || event.detail.url !== document.baseURI) return

  event.preventDefault()
  behind = true
})

// Перечитування, про яке людина не просила, робочої сторінки не забирає: на обрив Turbo відповідає повним
// перезавантаженням, тобто сторінкою «немає інтернету», а на 5xx — сторінкою помилки, з якої вороття немає.
// Лишаємо, що є, і кажемо, що воно могло застаріти; те саме — для фрейма, що не довантажився. Слова про форму, що не
// дійшла, це не заступає: обриває їх той самий звʼязок, а не знати про свою дію людині дорожче.
const sayStale = () => { if (!notice?.isConnected) say("refresh_lost") }

function refreshLost(event) {
  if (event.target === document.documentElement) {
    const visit = Turbo.navigator.currentVisit
    if (!visit?.isPageRefresh) return

    visit.fail() // без цього візит лишився б початим, і кожен наступний сигнал Turbo відкидав би
  }
  event.preventDefault()
  behind = true
  sayStale()
}

document.addEventListener("turbo:fetch-request-error", (event) => {
  if (event.target.matches("html, turbo-frame")) refreshLost(event)
})

document.addEventListener("turbo:before-fetch-response", (event) => {
  const { target, detail: { fetchResponse } } = event
  if (target.matches("html, turbo-frame[loading]") && (fetchResponse.serverError || edgeAnswer(fetchResponse))) refreshLost(event)
})

// Обрив посеред тіла — те саме. А перехід, про який просили, кінчаємо так, як Turbo кінчає його на обриві до
// заголовків: сторінку довозить сам браузер.
document.addEventListener("turbo:before-fetch-response", async (event) => {
  const { target, detail: { fetchResponse } } = event
  if (!target.matches("html, turbo-frame") || !await brokenOff(fetchResponse)) return

  refreshLost(event)
  if (target.matches("html")) Turbo.navigator.currentVisit?.requestErrored()
})

addEventListener("online", () => { if (behind) catchUp() })

// Та сама підписка підключилась удруге — отже, був час, коли сторінка не слухала: сон телефона, обрив, перезапуск
// сервера. Те саме, коли перша запізнилась: телефон ліг у кишеню раніше, ніж підключився сокет.
// 🔴 Судить САМ СОКЕТ, а не атрибут: `connected` знімає й морф, а в радіотіні не знімає ніхто — старий сокет на закриття не
// відповідає, і ActionCable кидає його мовчки. Те саме підтвердження на тому самому сокеті — не обрив: знімок,
// намальований першим, і свіжа сторінка просять один стрім, і обидва підтвердження дістаються їй.
// Де наздогнати нічим (`catch_up` немає), про обрив кажемо: пропущеного там уже не буде, а виглядає сторінка підключеною.
const heardOn = new WeakMap()
new MutationObserver(async (records) => {
  const { connection: { webSocket } } = await cable.getConsumer()
  for (const { target } of records) {
    if (!target.hasAttribute("connected") || heardOn.get(target) === webSocket) continue

    const again = heardOn.has(target)
    if ((again || behind || Date.now() - asked > 5000) && !catchUp() && again) sayStale()
    heardOn.set(target, webSocket)
  }
}).observe(document, { subtree: true, attributeFilter: ["connected"] })

// А закрив його сервер назавжди (`Session#close_sockets`: вхід скінчено, пароль дістав новий хеш, організація інша) — другого
// підключення не буде. Самим його тут не піднімаємо: імена стрімів на сторінці, можливо, вже чужі. Спершу вона перечитує
// себе — і показує форму входу або дістає чинні імена, — а сокет вертає вже свіжа (`turbo:load`). Діємо з другої перевірки,
// за 2–4 с: дія, що його закрила, могла ще везти сусідній вкладці нову cookie. Стеля: їде та відповідь довше — сторінка
// питає зі старою, тож показує форму входу при живому вході або лишається в попередній організації до її сигналу.
let closed = 0
setInterval(async () => {
  const { connection: { monitor } } = await cable.getConsumer()
  closed = listens() && !monitor.isRunning() ? closed + 1 : 0
  if (closed === 2 && !catchUp()) sayStale()
}, 2000)
