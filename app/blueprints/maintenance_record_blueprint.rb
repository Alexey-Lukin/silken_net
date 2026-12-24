# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class MaintenanceRecordBlueprint < Blueprinter::Base
  # `full_name` — тим самим правилом, що на сторінці: запис читає власник заліза, а чужа пошта — не його дані.
  def self.person(record, user)
    { id: user.id, first_name: user.first_name, last_name: user.last_name, full_name: record.name_of(user) }
  end

  identifier :id

  view :index do
    fields :action_type, :performed_at, :notes,
           :labor_hours, :parts_cost,
           :hardware_verified,
           :latitude, :longitude

    # [ARCH.103] `&.` несучий: суперечність було видно в ОДНОМУ payload'і — обидва
    # доданки чесно віддавались як `null`, а похідний `total_cost` поруч друкував
    # упевнений `0.0`. Інтегратор не мав жодного способу відрізнити «візит нічого
    # не коштував» від «вартість не вводили».
    field(:total_cost) { |r| r.total_cost&.round(2) }
    # [E.20] Стан заявки на біомасу — ДЕРИВАЦІЯ: `awaiting_attestation` або `nil`
    # (підписана заявка й не-biomass записи стану не мають).
    field(:biomass_claim_state) { |r| r.biomass_claim_state }
    field(:attested_at)
    field(:photo_count) { |r| r.photos.size }
    field(:maintainable_label) { |r| "#{r.maintainable_type} // #{r.maintainable&.display_identifier}" }

    field(:user) { |r| person(r, r.user) }
  end

  view :show do
    include_view :index

    # Показові поля заявки — лише на картці запису: у списку вони шум, а їхня
    # відсутність доти робила JSON-споживача сліпим рівно там само, де UI.
    fields :biomass_yield_kg
    # [E.20] JSON-клієнт повертає її в `PATCH …/attest` — підпис лягає на зміст, який він бачив.
    field(:content_version) { |r| r.content_version }
    # Хто, крім автора, правив зміст — засвідчувач мусить знати, чий текст підписує.
    field(:edited_by) { |r| r.editors.map { |editor| person(r, editor) } }

    field(:photo_urls) do |r|
      routes = Rails.application.routes.url_helpers
      r.photos.map do |photo|
        {
          id:        photo.id,
          thumb_url: routes.maintenance_record_photo_path(r, photo, variant: :thumb),
          full_url:  routes.maintenance_record_photo_path(r, photo),
          filename:  photo.filename.to_s,
          byte_size: photo.byte_size
        }
      end
    end
  end
end
