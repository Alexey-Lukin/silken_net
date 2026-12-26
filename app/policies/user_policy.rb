# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class UserPolicy < ApplicationPolicy
  def index?
    admin_or_above?
  end

  # [SEC.25 Ф2] Дзеркалить `Scope` — і саме тому знімається ПАРОЮ з ним. Доти обидва
  # робили виняток для платформеної ролі; тепер обидва питають одне: чи запис
  # належить організації, в контексті якої виконується запит.
  #
  # ⚠️ [UI.7] Дзеркалення трималось лише на НЕПОРОЖНЬОМУ контексті, і саме на
  # порожньому пара розходилась: тут `same_organization?` починається з
  # `organization_id.present?` і ВІДМОВЛЯЄ, а `Scope` фільтрував по `IS NULL` і
  # віддавав org-less рядки. Обидві половини тепер відповідають на nil однаково.
  #
  # ⚖️ [SEC.18, founder 2026-12-26] Чужий профіль — імʼя й пошта людини — лише тому, хто сам працює в лісі; свій — кожному.
  # Звужено знов обидві половини: на чужий номер замовник дістає 404, а не 403, що видавав би, хто існує.
  def show?
    same_organization?(record.organization_id) && (record.id == user.id || user.forest_commander?)
  end

  def me?
    true
  end

  class Scope < ApplicationPolicy::Scope
    def resolve
      return scope.none if no_acting_organization?

      members = scope.where(organization_id: organization_id)
      user.forest_commander? ? members : members.where(id: user.id)
    end
  end
end
