// SPDX-License-Identifier: AGPL-3.0-or-later
import { Controller } from "@hotwired/stimulus"
import L from "leaflet"

export default class extends Controller {
  static targets = ["node"]
  // [ARCH.84] Підпис стану «не виміряно» приходить із i18n через контейнер, а не
  // зашитим рядком: попап уже несе два англійські літерали (DID/Stress) — це борг
  // I18N.1, і збільшувати його новим станом не можна.
  static values = { unmeasuredLabel: String, deceasedLabel: String, apiKey: String }

  // 🔴 [UI.11] Полотно оголошує себе НЕПРОЗОРИМ для морфу — і це лік КОРЕНЯ, а не
  // обхід. Виміряно браузером: під `turbo-refresh-method: morph` (глобальний
  // метатег `DashboardLayout`) морф лишає САМ вузол на місці, тож Stimulus не
  // кличе ні `disconnect()`, ні `connect()`, — а idiomorph зносить його дітей,
  // яких немає в серверній відповіді. Панелі Leaflet: **7 → 0**, `this.map`
  // лишається вказувати на мертвий DOM. Контроль тим самим приладом:
  // `method: "replace"` дає 7 → 7.
  //
  // Механіка скіпу (`turbo.js` 2.0.23): `beforeNodeMorphed` шле cancelable
  // `turbo:before-morph-element` (:2344), а `morphNode` на `false` виходить
  // ДО `morphAttributes`/`morphChildren` (:1893-1899) — тобто одного слухача на
  // корені досить, усе піддерево лишається недоторканим.
  //
  // ⛔ НЕ `data-turbo-permanent`, хоч він дав би той самий скіп (:2343): той
  // заборонений у цьому дереві з нульовим винятком (`no_turbo_permanent_spec`),
  // і заслужено — permanent діє ще й на Drive-візитах, тобто заморозив би
  // серверні дані. Подієвий скіп вужчий: він стосується ВИКЛЮЧНО морфу.
  //
  // ⚠️ Стеля названа: морф більше не приносить сюди свіжий серверний список
  // вузлів. Це не втрата — доставку тримає власний тракт (`Tree#broadcast_map_update`
  // → `map_node_{id}`), а морф-refresh на цій сторінці й сьогодні не стається
  // (єдина форма `/dashboard` — перемикач мови — несе `turbo_action: "advance"`).
  // ⊕ Дім класу: `04_04 §8`. Сусідній won't-do про цей самий хук
  // (`FlashMessages`) сюди НЕ переноситься: утриманий flash бреше, бо є
  // ТВЕРДЖЕННЯМ про минулу дію; утримане полотно — лише оболонка рендеру.
  connect() {
    this.skipMorph = (event) => event.preventDefault()
    this.element.addEventListener("turbo:before-morph-element", this.skipMorph)
    this.ensureMap()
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
    this.map = L.map(this.element).setView([49.4444, 32.0598], 12)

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

    this.markerLayer = L.layerGroup().addTo(this.map)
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
    // [UI.11] Слухач знімається явно: `disconnect()` тут викликається на Drive-візиті
    // (де вузол таки пересаджують), і лишений слухач пережив би власний контролер.
    if (this.skipMorph) {
      this.element.removeEventListener("turbo:before-morph-element", this.skipMorph)
      this.skipMorph = null
    }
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
    // Turbo Drive Cache: видаляємо залишковий Leaflet DOM та CSS-класи,
    // щоб connect() міг ініціалізувати карту з чистого стану.
    this.element.replaceChildren()
    this.element.className = this.element.className.replace(/leaflet-\S+/g, '').trim()
  }

  // ⚡ [КЕНОЗИС]: Цей метод викликається АВТОМАТИЧНО, коли Turbo Stream
  // оновлює прихований <div> дерева в DOM. Ніякого ручного ActionCable!
  nodeTargetConnected(element) {
    this.ensureMap()
    this.updateMarker(element.dataset)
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

    // Смерть — факт СТАТУСУ, не здоровʼя, тож судиться ДО виміру: останній стрес мертвого
    // дерева фарбував би його живим. Суцільний сірий диск — не порожнє кільце
    // «не виміряно» — і без пульсу: пульс є заявою про живий сигнал.
    const iconHtml = data.status === "deceased"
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
    const icon = L.divIcon({ html: iconHtml, className: 'custom-tree-marker', iconSize: [16, 16], iconAnchor: [8, 8] })

    // Смерть мусить мати СЛОВО, не лише колір: у попапі й в імені маркера, яке читає
    // скрінрідер. Слово приходить зі сторінки (локаль глядача), а не з броадкасту вузла.
    const deceased = data.status === "deceased" ? this.deceasedLabelValue : null
    const popup = this.popupTemplate(did, stress, deceased)
    const name = deceased ? `${did} — ${deceased}` : did

    if (this.markers[did]) {
      // Якщо дерево вже на карті — просто оновлюємо його колір/іконку. Імʼя — окремо:
      // Leaflet переживає `setIcon` на тому самому елементі й `title` удруге не ставить.
      this.markers[did].setIcon(icon)
      this.markers[did].setPopupContent(popup)
      this.markers[did].getElement().title = name
    } else {
      // Нове дерево — розміщуємо його. `title:` несучий, не декор: Leaflet дає
      // маркеру role="button", і без імені це [serious] aria-command-name
      // (перша знахідка axe-lens, 2026-08-20).
      const marker = L.marker([lat, lng], { icon: icon, title: name }).bindPopup(popup)
      marker.addTo(this.markerLayer)
      this.markers[did] = marker

      // Авто-масштабування, щоб охопити весь сектор
      const group = new L.featureGroup(Object.values(this.markers))
      this.map.fitBounds(group.getBounds(), { padding: [40, 40], maxZoom: 16 })
    }
  }

  popupTemplate(did, stress, deceased) {
    // Останній стрес мертвого дерева не друкуємо: поруч зі словом про смерть він читався б
    // як його теперішній стан.
    if (deceased) return `<div class="font-mono text-[10px] text-black"><b>DID: ${did}</b><br>${deceased}</div>`

    const value = stress === null
      ? (this.unmeasuredLabelValue || "—")
      : `${(stress * 100).toFixed(1)}%`
    return `<div class="font-mono text-[10px] text-black"><b>DID: ${did}</b><br>Stress: ${value}</div>`
  }
}
