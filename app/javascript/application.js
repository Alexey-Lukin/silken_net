// SPDX-License-Identifier: AGPL-3.0-or-later
// Configure your import map in config/importmap.rb. Read more: https://github.com/rails/importmap-rails
import "@hotwired/turbo-rails"
import "controllers"

// Контрол із `data-autosubmit` надсилає свою форму, щойно вибір змінився (перемикач мови).
// Слухач тут, а не `onchange` у розмітці: CSP пускає inline-код лише з nonce, а
// атрибут-обробник його мати не може — під CSP_ENFORCE він мовчки перестає працювати.
document.addEventListener("change", (event) => {
  if (event.target.matches("[data-autosubmit]")) event.target.form.requestSubmit()
})

// Запит форми не дійшов: Turbo лише пише в консоль і знову вмикає кнопку, тож людина йшла, вважаючи дію
// виконаною, або тиснула наосліп. Слова й тон готує сервер (`FlashMessages`), тут — лише показ.
// ⛔ Не `turbo:fetch-request-error`: та подія летить і на передзавантаження посилання під курсором.
let lostNotice
document.addEventListener("turbo:submit-end", ({ detail: { error } }) => {
  lostNotice?.remove()
  if (!error) return

  lostNotice = document.getElementById("submission_lost").content.firstElementChild.cloneNode(true)
  document.getElementById("flash_assertive").append(lostNotice)
})

// На дію у фреймі сервер буває відповідає сторінкою без нього — протухла сесія, застаріла форма, 500.
// Turbo стирав вміст фрейма й писав «Content missing»; показуємо саму сторінку. Фрейм, що вантажиться
// сам (`loading`), не чіпаємо: про нього ніхто не просив, і відкритої сторінки він забирати не сміє.
document.addEventListener("turbo:frame-missing", (event) => {
  if (event.target.hasAttribute("loading")) return

  event.preventDefault()
  event.detail.visit(event.detail.response)
})

// А завантажився — і далі в ньому тисне людина (гортання хроніки), тож мітку знімаємо. Другого запиту це
// не робить: фрейм уже `complete`.
document.addEventListener("turbo:frame-load", ({ target }) => target.removeAttribute("loading"))
