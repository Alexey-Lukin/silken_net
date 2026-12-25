// SPDX-License-Identifier: AGPL-3.0-or-later
import { Controller } from "@hotwired/stimulus"

// [UI.3] SR-анонс кінця наказу актуатора. Слово складає сервер у рядку наказу, а мить дає морф: рядок, що був на екрані без
// нього, тепер його має. Рядок, який морф щойно вставив, скінчився не при нас — про нього мовчимо.
export default class extends Controller {
  static targets = ["region"]

  announce({ target, detail: { newElement } }) {
    const words = newElement?.dataset?.announcement
    if (words && !target.dataset.announcement) this.regionTarget.append(words, " ")
  }
}
