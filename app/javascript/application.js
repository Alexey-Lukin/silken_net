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
