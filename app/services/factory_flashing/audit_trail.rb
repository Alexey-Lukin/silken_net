# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.3] Factory Flashing — append-only audit trail writer.
#
# Closes the "physically flashed ↔ DB-registered" loop required by
# docs/03_06 §5 C. Each completed provisioning session materializes:
#
#   1. AuditLog(action: "factory_flash", auditable: hardware_key — a plan of a first provision has none, ...)
#      — chain-hashed by AuditLog before_create callback. Metadata carries
#        operator_id, supervisor_id, batch_id, flash_addr, rdp_level,
#        se_serial_hex (Гілка B), firmware_version, command transcript count.
#        Raw key bytes are NEVER persisted. A claimed run that failed leaves
#        "factory_flash_failed" instead (#record_failure!).
#   2. MaintenanceRecord(action_type: :installation, maintainable: device, ...)
#      — LIVE runs only: a dry-run is a plan, and nobody touched the board.
#        system_generated: true because the bench has no camera;
#        hardware_verified stays false — only the `verify` action raises it, by
#        the node's own pulse after performed_at (⚖️ UI.7).
#
# Both writes occur inside the surrounding ActiveRecord::Base.transaction
# opened by Session, so a HardwareKey row that fails to materialize also
# rolls back the audit entries. AuditLog#chain_hash is computed on
# before_create; the chain stays intact because rolled-back rows never
# reach the chain. The failure row is written after that rollback, in one
# transaction with the session's `failed`.
module FactoryFlashing
  class AuditTrail
    Result = Struct.new(:audit_log, :maintenance_record, keyword_init: true)

    # @param session       [ProvisioningSession]
    # @param device        [Tree|Gateway]
    # @param hardware_key  [HardwareKey]
    # @param transcript    [Array<FactoryFlashing::Executor::Result>, nil] nil — прогін обірвався без підсумку, і
    #   скільки команд він устиг, не знає ніхто
    # @param key_epoch     [Integer, nil] [FW.17] епоха кореня, яку ПРОШИВАЛИ (у
    #   dry-run — заплановану, БД її не бачить); nil → епоха рядка.
    def initialize(session:, device:, hardware_key:, transcript:, key_epoch: nil)
      @session = session
      @device = device
      @hardware_key = hardware_key
      @transcript = transcript
      @key_epoch = key_epoch || hardware_key&.epoch
    end

    def record!
      Result.new(
        audit_log:          create_audit_log(action: "factory_flash", dry_run: dry_run?),
        maintenance_record: (create_maintenance_record unless dry_run?)
      )
    end

    # Прогін, що забрав схвалення, вже міг стерти чи переписати ключі плати, а рядок сесії ніщо не запечатує. Причина тут —
    # клас помилки або сесія, що закрила обірваний прогін; проза лишається в `error_message`, бо рядка журналу не виправити.
    def record_failure!(**cause)
      create_audit_log(action: "factory_flash_failed", **cause)
    end

    private

    # Exit-status є лише в команди, яку справді запускали (Executor).
    def dry_run?
      @transcript.all? { |r| r.status.nil? }
    end

    def create_audit_log(action:, **details)
      AuditLog.create!(
        user:           @session.operator,
        organization:   @session.operator.organization,
        action:         action,
        auditable:      (@hardware_key if @hardware_key&.persisted?), # незбережений ключ плану асоціація зберегла б сама
        metadata:       audit_metadata.merge(details).compact
      )
    end

    def audit_metadata
      {
        session_id:        @session.id,
        device_uid:        @session.device_uid,
        device_type:       @device.class.name,
        silicon_uid_hex:   (@device.silicon_uid_hex if @device.is_a?(Tree)),
        key_epoch:         (@key_epoch if @device.is_a?(Tree)),
        gilka:             @session.gilka,
        operator_id:       @session.operator_id,
        supervisor_id:     @session.supervisor_id,
        batch_id:          @session.batch_id,
        flash_addr:        @session.flash_addr,
        rdp_level:         @session.rdp_level,
        se_serial_hex:  @session.se_serial_hex,
        firmware_version:  @session.firmware_version,
        command_count:     @transcript&.size
      }
    end

    def create_maintenance_record
      MaintenanceRecord.create!(
        maintainable: @device,
        user:         @session.operator,
        action_type:  :installation,
        performed_at: Time.current,
        notes:        notes_text,
        system_generated: true
      )
    end

    def notes_text
      lines = [
        "Factory Flash session ##{@session.id}",
        "Batch: #{@session.batch_id}",
        "Gilka: #{@session.gilka}",
        "RDP Level: #{@session.rdp_level}",
        "Firmware: #{@session.firmware_version}"
      ]
      lines << "ATECC serial: #{@session.se_serial_hex}" if @session.se_serial_hex.present?
      lines.join(" | ")
    end
  end
end
