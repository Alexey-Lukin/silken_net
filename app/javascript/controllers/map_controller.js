// SPDX-License-Identifier: AGPL-3.0-or-later
import { Controller } from "@hotwired/stimulus"
import L from "leaflet"

// Полотном володіє Leaflet, вузлами даних — сервер, тож вони стоять ПОРУЧ, а не одне в одному: прибираючи своє,
// контролер зносив би й серверне, і сторінка з кешу Turbo («Назад») вертала б порожню мапу.
export default class extends Controller {
  static targets = ["canvas", "node"]
  // [ARCH.84] Підпис стану «не виміряно» приходить із i18n через контейнер, а не
  // зашитим рядком: попап уже несе два англійські літерали (DID/Stress) — це борг
  // I18N.1, і збільшувати його новим станом не можна.
  static values = { unmeasuredLabel: String, deceasedLabel: String, threats: Object, apiKey: String }

  // Вигляд підганяємо РАЗ, коли всі вузли розмітки вже стали маркерами (вони приходять до `connect()`), і без анімації:
  // Leaflet відкладає її на наступний кадр, тож підгонка на кожне дерево лишала останньою найпершу — і далекий ліс
  // стояв за краєм екрана без жодного знаку.
  connect() {
    this.ensureMap()

    const forest = this.markerLayer.getBounds()
    if (forest.isValid()) this.map.fitBounds(forest, { padding: [40, 40], maxZoom: 16, animate: false })
  }

  // 🔴 [UI.11] Полотно НЕПРОЗОРЕ для морфу: сервер віддає його порожнім, тож idiomorph зніс би панелі Leaflet, а сам
  // вузол лишив — `disconnect()`/`connect()` не покликались би, і `this.map` вказував би на мертвий DOM (виміряно:
  // панелей 7 → 0). Скасованої події на полотні досить: у піддерево морф тоді не заходить.
  // ⛔ НЕ `data-turbo-permanent`: він діє й на звичайних візитах, тобто заморозив би серверне, і заборонений деревом
  // (`no_turbo_permanent_spec`). Дім класу — `04_04 §8`.
  keepCanvas(event) {
    event.preventDefault()
  }

  // Перечитана сторінка міняє вузли даних на місці, а Stimulus чує лише появу та зникнення.
  redraw() {
    this.nodeTargets.forEach((node) => this.updateMarker(node.dataset))
  }

  // ⚠️ Stimulus піднімає targetObserver РАНІШЕ за controller.connect(), тож для
  // вузлів, уже присутніх у розмітці, `nodeTargetConnected` приходить ПЕРШИМ.
  // Доки ініціалізація жила просто в `connect()`, перше ж геолоковане дерево
  // ловило `this.markers` як undefined, виняток валив реєстрацію контролера
  // цілком — і мапа не будувалась саме тоді, коли їй було що показати.
  // Тому ініціалізація ідемпотентна й кличеться з обох входів. [TEST.7]
  ensureMap() {
    if (this.map) return

    // Ініціалізація карти. Координати за замовчуванням (Черкаси)
    this.map = L.map(this.canvasTarget).setView([49.4444, 32.0598], 12)

    // [UI.1] Тайл їде за ТЕМОЮ ОС, не хардкодом: раніше dark_all стояв літералом,
    // і у світлій темі карта лишалась чорною плитою посеред світлої сторінки.
    // matchMedia тут — НЕ повернення JS-тумблера (⚖️ 08-08: тему обирає ОС, JS у
    // CSS-ланцюгу немає): Leaflet-тайли — растрові URL, media-query їх не
    // перемкне за побудовою, тож контролер читає ту САМУ ОС-перевагу, що й CSS.
    this.themeQuery = window.matchMedia("(prefers-color-scheme: dark)")
    this.tileLayer = L.tileLayer(this.tileUrl(this.themeQuery.matches), {
      // 🔴 Атрибуція — ВИМОГА ЛІЦЕНЗІЇ, не підпис. Дані OSM ліцензовані ODbL (§4.3
      // вимагає називати джерело в кожному похідному творі), тайли — за умовами CARTO.
      // Доти тут стояв самий лише наш рядок, який ЗАМІЩАВ обидва джерела; власний
      // підпис лишається, але ПОРУЧ, а не замість.
      attribution:
        '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors ' +
        '&copy; <a href="https://carto.com/attributions">CARTO</a> // Silken Net Geospatial Oracle',
      maxZoom: 19
    }).addTo(this.map)

    // Живе перемикання разом з ОС (слухач знімається в disconnect())
    this.onThemeChange = (event) => this.tileLayer.setUrl(this.tileUrl(event.matches))
    this.themeQuery.addEventListener("change", this.onThemeChange)

    this.markerLayer = L.featureGroup().addTo(this.map)
    this.markers = {} // Банк пам'яті: DID -> Marker

    // Захист від багів рендерингу в прихованих вкладках
    this.resizeTimeout = setTimeout(() => this.map.invalidateSize(), 200)
  }

  // Обидві теми — CARTO basemaps (та сама ліцензія/атрибуція, той самий CDN).
  // [UI.19] CARTO basemaps вимагають (безкоштовний) API-ключ — `?key=` на кожному URL тайла.
  // Ключ публічний за природою (їде в запитах браузера; CARTO обмежує його за referrer) і
  // приходить Stimulus-значенням `map-api-key` з ENV["CARTO_API_KEY"] (Dashboard::Map).
  // Без ключа — теперішній keyless URL (grace-шлях), ніколи не зламана карта.
  tileUrl(dark) {
    const style = dark ? "dark_all" : "light_all"
    const key = this.hasApiKeyValue && this.apiKeyValue ? `?key=${encodeURIComponent(this.apiKeyValue)}` : ""
    return `https://{s}.basemaps.cartocdn.com/${style}/{z}/{x}/{y}{r}.png${key}`
  }

  disconnect() {
    if (this.themeQuery && this.onThemeChange) {
      this.themeQuery.removeEventListener("change", this.onThemeChange)
      this.themeQuery = null
      this.onThemeChange = null
    }
    clearTimeout(this.resizeTimeout)
    if (this.map) {
      this.map.off()
      this.map.remove()
      this.map = null
    }
    this.markerLayer = null
    this.markers = {}
  }

  // ⚡ [КЕНОЗИС]: Цей метод викликається АВТОМАТИЧНО, коли Turbo Stream
  // оновлює прихований <div> дерева в DOM. Ніякого ручного ActionCable!
  nodeTargetConnected(element) {
    this.ensureMap()
    this.updateMarker(element.dataset)
  }

  // Стрім заміняє вузол свіжим із тим самим id — це не зникнення, і маркер із відкритим попапом лишається.
  nodeTargetDisconnected({ id, dataset }) {
    if (document.getElementById(id)) return

    this.markers[dataset.did]?.remove()
    delete this.markers[dataset.did]
  }

  updateMarker(data) {
    const lat = parseFloat(data.lat)
    const lng = parseFloat(data.lng)
    const did = data.did

    // 🔴 [ARCH.84] «Не виміряно» — ОКРЕМИЙ канал, не четвертий колір. Колір тут
    // це рампа ЗДОРОВʼЯ (emerald→yellow→red), і додати до неї сірий означало б
    // сказати, що невиміряне дерево має якесь здоровʼя. Тому при відсутньому
    // вимірі рампа просто ЗНИКАЄ: маркер лишається порожнім кільцем без заливки
    // й БЕЗ `animate-ping` — пульс є заявою про живий сигнал, а ми його не маємо.
    // ⚠️ `data.stress` відсутній ≠ нуль: доти тут стояв `|| 0`, і нуль читався як
    // ідеальний гомеостаз (`map_node.rb` більше не друкує атрибут без виміру).
    const measured = data.stress !== undefined && data.stress !== ""
    const stress = measured ? parseFloat(data.stress) : null

    if (isNaN(lat) || isNaN(lng)) return

    // Сигнал перечитує всі вузли разом, а змінилось кілька.
    const drawn = JSON.stringify(data)
    if (this.markers[did]?.drawn === drawn) return

    // Рід критичної тривоги → [знак, слово] зі сторінки.
    const threat = data.threat && (this.threatsValue[data.threat] ?? ["⚠", data.threat])

    // Емоційна палітра дерева. [UI.1] Здорова гілка читає БРЕНД із CSS-дому
    // (`--gaia-primary` у @theme) — палітра поїде, мапа поїде за нею; тіні
    // деривуються hex-alpha з того самого значення, щоб не розколоти пару.
    // Сигнальні червоний/жовтий — НЕ бренд: та сама оголошена сигнальна
    // hex-пара, що LED-глоу (`shadow-[0_0_8px_#ef4444]` в allowlist gaia_lint).
    let color = getComputedStyle(document.documentElement)
      .getPropertyValue("--gaia-primary").trim() || "#10b981"
    let shadow = color + "80" // 50 % alpha

    // [ARCH.99] Жовтий тримає ОДИН операнд — стрес. Другим стояв `charge < 30`,
    // а здорове дерево давало 18 %: умова була істинна завжди, тож смарагдовий
    // рядком вище не міг дожити до кінця функції для ЖОДНОГО вузла.
    // ⊕ `removed` лишається червоним і БЕЗ виміру: це факт статусу, не здоровʼя.
    if ((measured && stress > 0.8) || data.status === "removed") {
      color = "#ef4444" // Red (Термінальний стрес / Фрод)
      shadow = color + "cc" // 80 % alpha
    } else if (measured && stress > 0.4) {
      color = "#eab308" // Yellow (Аномалія)
      shadow = color + "99" // 60 % alpha
    }

    // Тривога — ПЕРЕД усім: стрес сьогодні не міряє ніхто, і палаюче дерево стояло б тим самим порожнім кільцем, що й
    // спокійне. Знак — самого роду тривоги (вогонь ⊥ мовчання), а не колір: червоним уже позначено зняте дерево.
    // Смерть — факт СТАТУСУ, не здоровʼя, тож судиться ДО виміру: останній стрес мертвого
    // дерева фарбував би його живим. Суцільний сірий диск — не порожнє кільце
    // «не виміряно» — і без пульсу: пульс є заявою про живий сигнал.
    const iconHtml = threat
      ? `
      <div class="relative w-6 h-6 rounded-full border-2 flex items-center justify-center text-xs z-10" aria-hidden="true"
           style="background-color: #ffffff; border-color: #ef4444; box-shadow: 0 0 15px #ef4444cc;">${threat[0]}</div>
    `
      : data.status === "deceased"
      ? `
      <div class="relative w-4 h-4">
        <div class="relative w-4 h-4 rounded-full border-2 border-black z-10" style="background-color: #6b7280;"></div>
      </div>
    `
      : (!measured && data.status !== "removed")
      ? `
      <div class="relative w-4 h-4">
        <div class="relative w-4 h-4 rounded-full border-2 border-dashed border-gray-400 bg-transparent z-10"></div>
      </div>
    `
      : `
      <div class="relative w-4 h-4">
        <div class="absolute inset-0 rounded-full animate-ping opacity-75" style="background-color: ${color};"></div>
        <div class="relative w-4 h-4 rounded-full border-2 border-black z-10 transition-colors duration-500"
             style="background-color: ${color}; box-shadow: 0 0 15px ${shadow};"></div>
      </div>
    `
    const size = threat ? 24 : 16
    const icon = L.divIcon({ html: iconHtml, className: 'custom-tree-marker', iconSize: [size, size], iconAnchor: [size / 2, size / 2] })

    // Тривога й смерть мусять мати СЛОВО, не лише знак: у попапі й в імені маркера, яке читає
    // скрінрідер. Слово приходить зі сторінки (локаль глядача), а не з броадкасту вузла.
    const deceased = data.status === "deceased" ? this.deceasedLabelValue : null
    const words = [threat?.[1], deceased].filter(Boolean)
    const popup = this.popupTemplate(did, stress, words, deceased)
    const name = [did, ...words].join(" — ")

    if (this.markers[did]) {
      // Якщо дерево вже на карті — просто оновлюємо його місце й колір/іконку. Імʼя — окремо:
      // Leaflet переживає `setIcon` на тому самому елементі й `title` удруге не ставить.
      // Мапу до попапа веде натискання, а не свіжі дані (`autoPan`): людина вже могла відвести її деінде.
      const { options } = this.markers[did].getPopup()
      options.autoPan = false
      this.markers[did].setLatLng([lat, lng])
      this.markers[did].setIcon(icon)
      this.markers[did].setPopupContent(popup)
      options.autoPan = true
      this.markers[did].getElement().title = name
    } else {
      // Нове дерево — розміщуємо його. `title:` несучий, не декор: Leaflet дає
      // маркеру role="button", і без імені це [serious] aria-command-name
      // (перша знахідка axe-lens, 2026-08-20).
      const marker = L.marker([lat, lng], { icon: icon, title: name }).bindPopup(popup)
      marker.addTo(this.markerLayer)
      this.markers[did] = marker
    }

    // Поверх сусідів: на дрібному зумі маркери лягають один на одного, і тривога не сміє опинитись під спокійним.
    this.markers[did].setZIndexOffset(threat ? 1000 : 0)
    this.markers[did].drawn = drawn
  }

  popupTemplate(did, stress, words, deceased) {
    const lines = [`<b>DID: ${did}</b>`, ...words]
    // Останній стрес мертвого дерева не друкуємо: поруч зі словом про смерть він читався б
    // як його теперішній стан.
    if (!deceased) lines.push(`Stress: ${stress === null ? (this.unmeasuredLabelValue || "—") : `${(stress * 100).toFixed(1)}%`}`)
    return `<div class="font-mono text-[10px] text-black">${lines.join("<br>")}</div>`
  }
}
