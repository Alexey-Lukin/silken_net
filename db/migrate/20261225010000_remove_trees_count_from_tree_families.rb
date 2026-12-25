# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.36 · ARCH.83] Лічильника `tree_families.trees_count` не читає жодна поверхня: «популяцію» рахують у лісі глядача
# (`TreeFamiliesController#populations`), бо лічильник ішов по всій платформі. Писали ж його на кожне дерево — в один
# рядок породи, тож паралельне заведення стояло в черзі за його замком. `restrict_with_error` питав порожність у нього
# ж; без колонки питає базу.
#
# `safety_assured` — названа підстава, не обхід (прецедент `RemoveW2TreeStatusChangedAt`): двокроковий танець стереже
# rolling-деплой із ЖИВИМИ даними, а canopy — у Фазі ∅ (`terraform/posture.auto.tfvars`), на підйомі її ПЕРЕЗАСІВАЮТЬ, і
# `db:prepare` вантажить `structure.sql`, тож там ця міграція не виконається взагалі; production не деплоївся. CHECK-обмежень
# й індексів, що називали б колонку, немає.
#
# Відкат: образ, старіший за цей коміт, після `up` не створить жодного дерева — його `counter_cache` пише колонку, якої
# вже немає. `down` повертає її нулями: порахувати наново — `TreeFamily.reset_counters`.
class RemoveTreesCountFromTreeFamilies < ActiveRecord::Migration[8.1]
  def change
    safety_assured { remove_column :tree_families, :trees_count, :integer, default: 0, null: false }
  end
end
