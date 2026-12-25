# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.3] Factory Flashing Pipeline — operator CLI.
#
# Three-step workflow enforcing the 2-Person Rule documented in
# docs/03_06 §5 C:
#
#   rake factory:flash[device_uid,batch_id,gilka,operator_id,supervisor_id,firmware_version]
#     → creates a ProvisioningSession in :pending and prints session id
#
#   rake factory:approve[session_id]
#     → supervisor moves :pending → :supervisor_approved
#
#   rake factory:execute[session_id]
#     → runs FactoryFlashing::Session.run (dry-run by default,
#       EXECUTE=1 spawns real subprocesses).
namespace :factory do
  desc "Create a Factory-Flashing session (status=pending). Args: device_uid (Tree = 24-hex silicon UID; Gateway = uid), batch_id, gilka, operator_id, supervisor_id, firmware_version. Tree-create: CLUSTER_ID + TREE_FAMILY_ID env. Set ATECC_SERIAL=… for gilka=B. RDP_LEVEL=0|1 (default 1 = pilot; production 0) — the session rejects 2: L2 is burned outside this pipeline (SEC.2, 03_05 §3.6)."
  task :flash, %i[device_uid batch_id gilka operator_id supervisor_id firmware_version] => :environment do |_t, args|
    abort "Usage: rake factory:flash[device_uid,batch_id,gilka,operator_id,supervisor_id,firmware_version]" if args.values_at(:device_uid, :batch_id, :gilka, :operator_id, :supervisor_id, :firmware_version).any?(&:blank?)

    # [FW.54] Tree-провіженінг однопрохідний: у позиції device_uid — 24-hex
    # кремнієвий UID (SWD-read: `FactoryFlashing::CommandBuilder.preflight_commands`);
    # DID деривується тут (murmur3-fmix32, 03_01 §7), Tree resolve'иться
    # (create → CLUSTER_ID + TREE_FAMILY_ID env). Голий "SNET-" DID
    # приймається лише для дерева, що ВЖЕ має кремнієвий паспорт (re-flash),
    # та для Gateway (як досі).
    identifier = args[:device_uid].to_s.strip.upcase
    cluster_id, tree_family_id = ENV.values_at("CLUSTER_ID", "TREE_FAMILY_ID")
    device = session = nil

    # Пристрій і сесія — одна транзакція: відхилена сесія (RDP_LEVEL=2, оператор = супервайзер, хибний id) не лишає
    # по собі дерева, що тримало б плату в кластері з того самого хибного запуску, — перенести її вже не можна.
    begin
      ActiveRecord::Base.transaction do
        if SilkenNet::DidDerivation::UID_HEX_FORMAT.match?(identifier)
          device = FactoryFlashing::TreeResolver.resolve!(uid_hex: identifier, cluster_id: cluster_id, tree_family_id: tree_family_id)
        else
          device = Tree.find_by(did: identifier) || Gateway.find_by(uid: identifier)
          if device.is_a?(Tree) && device.silicon_uid_hex.blank?
            abort "⛔ Tree #{identifier} без кремнієвого паспорта: post-FW.54 кремній оголосить " \
                  "деривований DID, не цей. Передай 24-hex UID плати замість DID."
          end
          FactoryFlashing::TreeResolver.guard_reprovision!(device, cluster_id: cluster_id) if device
        end

        session = ProvisioningSession.create!(
          device_uid:       device&.display_identifier || identifier,
          batch_id:         args[:batch_id],
          gilka:            args[:gilka],
          operator_id:      Integer(args[:operator_id]),
          supervisor_id:    Integer(args[:supervisor_id]),
          firmware_version: args[:firmware_version],
          se_serial_hex: (args[:gilka] == "B" ? ENV["ATECC_SERIAL"] : nil),
          rdp_level:        Integer(ENV.fetch("RDP_LEVEL", 1))
        )
      end
    rescue FactoryFlashing::TreeResolver::CollisionError,
           FactoryFlashing::TreeResolver::MissingAttributesError,
           FactoryFlashing::TreeResolver::PlacementError,
           ArgumentError => e
      abort "⛔ #{e.message}"
    end

    if device
      puts "#{device.is_a?(Tree) ? '🌳' : '👑'} #{identifier} → #{device.display_identifier} · " \
           "кластер «#{device.cluster&.name}» (##{device.cluster_id}) · #{device.try(:status) || device.state}" \
           "#{' (Tree створено; живим його зробить реєстрація біля дерева)' if device.previously_new_record?}"
    end
    if device.is_a?(Tree) && tree_family_id.present? && tree_family_id.to_i != device.tree_family_id
      warn "⚠️ TREE_FAMILY_ID=#{tree_family_id} не застосовано: порода лишається з бази — " \
           "«#{device.tree_family.name}» (##{device.tree_family_id})"
    end
    puts "✅ Session ##{session.id} created (state=pending). Next: rake 'factory:approve[#{session.id}]'"
  end

  desc "Supervisor authenticates + approves a pending session. Args: session_id. Requires SUPERVISOR_PASSWORD + SUPERVISOR_OTP env (the supervisor's OWN password and current TOTP code — 2-Person Rule, SEC.3); a supervisor without MFA cannot approve."
  task :approve, %i[session_id] => :environment do |_t, args|
    session = ProvisioningSession.find(Integer(args[:session_id]))
    password = ENV["SUPERVISOR_PASSWORD"]
    otp      = ENV["SUPERVISOR_OTP"]
    if password.blank? || otp.blank?
      abort "SUPERVISOR_PASSWORD and SUPERVISOR_OTP env required — supervisor ##{session.supervisor_id} must authenticate the approval with password + TOTP (2-Person Rule, SEC.3)"
    end

    begin
      session.approve_with_credentials!(password, otp: otp)
    rescue ProvisioningSession::SupervisorAuthError => e
      abort "Approval rejected: #{e.message}"
    end

    puts "✅ Session ##{session.id} approved by supervisor ##{session.supervisor_id} (password + TOTP). Next: EXECUTE=1 rake 'factory:execute[#{session.id}]' " \
         "(without EXECUTE=1 it touches no board and spends no approval)"
  end

  desc "Execute a supervisor-approved session (dry-run unless EXECUTE=1). Args: session_id. Production burns RDP L2 outside this pipeline (SEC.2, 03_05 §3.6: RDP_LEVEL=0 here → self-test → WRP → L2). A Queen is recognized by the name on her page 127: her own board needs no announcement, another Queen's is refused. An already-provisioned board with neither a silicon passport nor a name needs REFLASH_ACK=<device_uid> — the key-page erase is irreversible. A master key other than the one the last flashed tree was made with is refused; a real master rotation is announced per device with NEW_MASTER_ACK=<device_uid> (06_04 §5.8). After a DB rollback a tree is re-flashed only with EPOCH_FLOOR=<n> above any epoch of the fleet: the row has forgotten the one on the chip (06_06 §5.8). A station with several ST-LINK probes needs STLINK_SN=<probe serial>: every line reconnects, and only the first checks the board's passport."
  task :execute, %i[session_id] => :environment do |_t, args|
    session = ProvisioningSession.find(Integer(args[:session_id]))
    dry_run = ENV["EXECUTE"] != "1"

    executor = FactoryFlashing::Executor.new(dry_run: dry_run)
    outcome  = FactoryFlashing::Session.run(session: session, executor: executor)

    if dry_run
      puts "📝 Session ##{session.id}: plan only, approval not spent. Flash: EXECUTE=1 rake 'factory:execute[#{session.id}]'"
    else
      puts "✅ Session ##{session.id} completed (gilka=#{session.gilka})"
    end
    puts "   HardwareKey:  ##{outcome.hardware_key.id}" if outcome.hardware_key.persisted? # план першого провіжну рядка не пише
    puts "   AuditLog:     ##{outcome.audit_log.id}"
    puts "   Commands:     #{outcome.transcript.size}"
    if outcome.se_transcript
      puts "   ATCA stmts:   #{outcome.se_transcript.statements.size}"
    end
    # Не секрет і єдина копія поза базою: сімʼя голосу лишилась на чипі, і після відкату бази без цього рядка
    # підписів Королеви не звірити нічим (06_06 §5.8). План її не шив, а в рядку ще старий ключ.
    voice = outcome.hardware_key.ed25519_public_key_hex unless dry_run
    puts "   QATT pubkey:  #{voice} (збережи в протоколі станції)" if voice
  end
end
