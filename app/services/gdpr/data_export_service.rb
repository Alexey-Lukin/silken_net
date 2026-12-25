# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Gdpr
  # [SEC.18] DSAR-експорт (GDPR Art.15 право доступу + Art.20 портованість):
  # структурований машиночитний зліпок УСІХ user-owned персональних даних.
  #
  # Периметр = кожне місце бази, що вказує на людину (`04_01 §11`): рядок users і всі зовнішні ключі на нього — новий
  # ключ без місця тут червонить `spec/services/gdpr/data_export_service_spec.rb`. Org-owned дані
  # (clusters/trees/gateways) свідомо ПОЗА експортом — вони належать організації, а «у дерев немає GDPR-даних»
  # (`03_04 §6.3`).
  #
  # Чужого не несе (Art. 15(4)): хто підписав чи правив ваш запис, хто змінив вам роль, що написав автор запису, який ви
  # лише засвідчили, — дані інших людей.
  #
  # КРЕДЕНШЕЛИ НЕ віддаються (password_digest · otp_secret · recovery_codes):
  # DSAR віддає дані ПРО особу, а не секрети
  # автентифікації — їх віддача створила б нову витікову поверхню, і жоден
  # DSAR-прецедент (експорти великих платформ) секретів не включає.
  #
  # 🔒 Стеля названа: фотодокази їдуть МЕТАДАНИМИ (filename/byte_size/…), не
  # байтами — оригінали (свідомо з EXIF, ⚖️ 2026-08-20) віддає
  # `maintenance_record_photos#show` під входом і org-скоупом; JSON із
  # вбудованими блобами був би і крихкий, і марний для портованості.
  class DataExportService < ApplicationService
    FORMAT_VERSION = 2
    # Номери інших людей у `metadata`: погоджувач прошивання (`FactoryFlashing::AuditTrail`) і стертий субʼєкт
    # (`AnonymizeUserService`, коли акт веде оператор).
    OTHER_PEOPLE = %w[supervisor_id subject_user_id].freeze

    def initialize(user)
      @user = user
    end

    def perform
      {
        format_version: FORMAT_VERSION,
        generated_at: Time.current.iso8601,
        user: user_payload,
        sessions: sessions_payload,
        audit_trail: audit_logs_payload,
        audit_trail_about_you: audit_logs_about_subject_payload,
        maintenance_records: maintenance_records_payload,
        records_of_others: records_of_others_payload,
        alerts: alerts_payload,
        device_commands: device_commands_payload,
        flashing_sessions: flashing_sessions_payload,
        system_parameters: system_parameters_payload
      }
    end

    private

    def user_payload
      {
        id: @user.id,
        email_address: @user.email_address,
        first_name: @user.first_name,
        last_name: @user.last_name,
        push_token: @user.push_token,
        locale: @user.locale,
        role: @user.role,
        organization_name: @user.organization&.name,
        mfa_enabled: @user.mfa_enabled?,
        otp_last_used_at: @user.otp_last_used_at&.iso8601,
        created_at: @user.created_at.iso8601,
        last_seen_at: @user.last_seen_at&.iso8601
      }
    end

    def sessions_payload
      @user.sessions.order(:created_at).map do |s|
        {
          ip_address: s.ip_address,
          user_agent: s.user_agent,
          created_at: s.created_at.iso8601,
          last_active_at: s.updated_at.iso8601
        }
      end
    end

    # Субʼєкт як АКТОР журналу: «хто і звідки прийшов» — персональні дані
    # саме актора, тож рядки віддаються цілком. ip/ua — розшифровані його ж
    # ключем [SEC.18 форма B]; сирі колонки несуть шифротекст і не віддаються.
    def audit_logs_payload
      @user.audit_logs.order(:created_at).map do |log|
        {
          action: log.action,
          auditable_type: log.auditable_type,
          auditable_id: log.auditable_id,
          metadata: log.metadata.except(*OTHER_PEOPLE),
          ip_address: log.readable_ip_address,
          user_agent: log.readable_user_agent,
          created_at: log.created_at.iso8601
        }
      end
    end

    # Дію над людиною пише система або адміністратор, тож у `audit_trail` її немає: зміна ролі, перехід між організаціями.
    # Хто діяв і звідки, не кажемо — це вже про нього.
    def audit_logs_about_subject_payload
      AuditLog.where(auditable_type: "User", auditable_id: @user.id).where.not(user_id: @user.id)
              .order(:created_at).map do |log|
        { action: log.action, metadata: log.metadata, created_at: log.created_at.iso8601 }
      end
    end

    def maintenance_records_payload
      @user.maintenance_records.includes(photos_attachments: :blob).order(:performed_at).map do |mr|
        {
          id: mr.id,
          action_type: mr.action_type,
          maintainable_type: mr.maintainable_type,
          maintainable_id: mr.maintainable_id,
          performed_at: mr.performed_at&.iso8601,
          notes: mr.notes,
          latitude: mr.latitude,
          longitude: mr.longitude,
          labor_hours: mr.labor_hours,
          parts_cost: mr.parts_cost,
          attested_at: mr.attested_at&.iso8601,
          photos: mr.photos.map do |photo|
            {
              filename: photo.filename.to_s,
              byte_size: photo.byte_size,
              content_type: photo.content_type,
              created_at: photo.created_at.iso8601
            }
          end
        }
      end
    end

    # Чужий запис, під яким стоїть підпис субʼєкта чи його правка: сам факт і час, без змісту. ⚠️ Свої слова в чужій
    # нотатці й додані туди фото людина тут не знайде: чиї вони, запис не памʼятає.
    # ⚠️ Стеля: цей розділ і тривоги читають таблицю цілком — індексу на `edited_by_ids` і `resolved_by` немає. Акт
    # рідкісний, рядків тисячі; на мільйонах — індекси (для масиву ще й `@>` замість `= ANY`).
    def records_of_others_payload
      others = MaintenanceRecord.where.not(user_id: @user.id)
      others.where(attested_by_id: @user.id).or(others.where("? = ANY (edited_by_ids)", @user.id))
            .order(:performed_at).map do |mr|
        {
          id: mr.id,
          action_type: mr.action_type,
          performed_at: mr.performed_at&.iso8601,
          edited_by_you: mr.edited_by_ids.include?(@user.id),
          attested_by_you_at: (mr.attested_at if mr.attested_by_id == @user.id)&.iso8601
        }
      end
    end

    # Останній запис журналу закритої тривоги — саме її закриття; текст там є, лише коли закривала людина словами.
    def alerts_payload
      EwsAlert.where(assigned_to_id: @user.id).or(EwsAlert.where(resolved_by: @user.id)).order(:created_at).map do |alert|
        closed = alert.resolved_by == @user.id
        {
          id: alert.id,
          alert_type: alert.alert_type,
          created_at: alert.created_at.iso8601,
          taken_at: (alert.assigned_at if alert.assigned_to_id == @user.id)&.iso8601,
          closed_at: (alert.resolved_at if closed)&.iso8601,
          closing_note: (alert.resolution_log.dig(-1, "text") if closed)
        }
      end
    end

    def device_commands_payload
      ActuatorCommand.where(user_id: @user.id).order(:created_at).map do |command|
        {
          id: command.id,
          actuator_id: command.actuator_id,
          command: command.command_payload,
          duration_seconds: command.duration_seconds,
          status: command.status,
          created_at: command.created_at.iso8601
        }
      end
    end

    def flashing_sessions_payload
      ProvisioningSession.where(operator_id: @user.id).or(ProvisioningSession.where(supervisor_id: @user.id))
                         .order(:created_at).map do |session|
        {
          id: session.id,
          your_role: session.operator_id == @user.id ? "operator" : "supervisor",
          device_uid: session.device_uid,
          state: session.state,
          created_at: session.created_at.iso8601,
          approved_at: session.supervisor_approved_at&.iso8601,
          completed_at: session.completed_at&.iso8601
        }
      end
    end

    def system_parameters_payload
      SystemParameter.where(updated_by_id: @user.id).order(:key).map do |parameter|
        { key: parameter.key, updated_at: parameter.updated_at.iso8601 }
      end
    end
  end
end
