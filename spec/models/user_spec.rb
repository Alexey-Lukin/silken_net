# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe User, type: :model do
  # --- ВАЛІДАЦІЇ ---

  describe "validations" do
    it "requires email_address" do
      user = build(:user, email_address: nil)
      expect(user).not_to be_valid
      expect(user.errors[:email_address]).to be_present
    end

    it "requires unique email_address" do
      create(:user, email_address: "taken@example.com")
      user = build(:user, email_address: "taken@example.com")
      expect(user).not_to be_valid
      expect(user.errors[:email_address]).to include("has already been taken")
    end

    it "requires valid email format" do
      user = build(:user, email_address: "not-an-email")
      expect(user).not_to be_valid
      expect(user.errors[:email_address]).to be_present
    end

    it "requires password on create" do
      user = described_class.new(email_address: "test@example.com", password: nil, role: :subscriber)
      expect(user).not_to be_valid
      expect(user.errors[:password]).to be_present
    end

    it "requires password of at least 12 characters" do
      user = build(:user, password: "short")
      expect(user).not_to be_valid
      expect(user.errors[:password]).to be_present
    end

    it "accepts valid password of 12+ characters" do
      user = build(:user, password: "password12345")
      expect(user).to be_valid
    end

    it "requires role" do
      user = build(:user, role: nil)
      expect(user).not_to be_valid
      expect(user.errors[:role]).to be_present
    end
  end

  # --- НОРМАЛІЗАЦІЯ ---

  describe "email normalization" do
    it "normalizes email_address to downcase and strips whitespace" do
      user = described_class.new(email_address: "  ADMIN@EXAMPLE.COM  ", password: "password12345", role: :admin)
      user.valid?
      expect(user.email_address).to eq("admin@example.com")
    end
  end

  # --- РОЛЬОВА МОДЕЛЬ (RBAC) ---

  describe "role enum" do
    it "defaults to subscriber" do
      user = described_class.new
      expect(user.role).to eq("subscriber")
    end

    it "defines all four roles" do
      expect(described_class.roles).to eq(
        "subscriber" => 0, "forester" => 1, "admin" => 2, "super_admin" => 3
      )
    end

    it "generates prefixed query methods" do
      user = build(:user, :admin)
      expect(user).to respond_to(:role_subscriber?, :role_forester?, :role_admin?, :role_super_admin?)
    end

    it "generates prefixed scopes" do
      expect(described_class).to respond_to(:role_subscriber, :role_forester, :role_admin, :role_super_admin)
    end
  end

  # --- #full_name ---

  describe "#full_name" do
    it "returns first and last name" do
      user = build(:user, first_name: "Olena", last_name: "Kovalenko")
      expect(user.full_name).to eq("Olena Kovalenko")
    end

    it "returns only first name when last name is blank" do
      user = build(:user, first_name: "Olena", last_name: "")
      expect(user.full_name).to eq("Olena")
    end

    it "returns only last name when first name is blank" do
      user = build(:user, first_name: "", last_name: "Kovalenko")
      expect(user.full_name).to eq("Kovalenko")
    end

    it "falls back to email when names are blank" do
      user = build(:user, first_name: nil, last_name: nil, email_address: "test@example.com")
      expect(user.full_name).to eq("test@example.com")
    end
  end

  # --- #forest_commander? ---

  describe "#forest_commander?" do
    it "returns true for admin" do
      expect(build(:user, :admin).forest_commander?).to be true
    end

    it "returns true for forester" do
      expect(build(:user, :forester).forest_commander?).to be true
    end

    it "returns true for super_admin" do
      expect(build(:user, :super_admin).forest_commander?).to be true
    end

    it "returns false for subscriber" do
      expect(build(:user, :subscriber).forest_commander?).to be false
    end
  end

  # --- #access_level (RBAC) ---

  describe "#access_level" do
    it "returns :system for super_admin" do
      user = create(:user, :super_admin)
      expect(user.access_level).to eq(:system)
    end

    it "returns :organization for admin with organization" do
      user = create(:user, :admin)
      expect(user.access_level).to eq(:organization)
    end

    it "returns :read_only for admin without organization" do
      user = create(:user, :admin, organization: nil)
      expect(user.access_level).to eq(:read_only)
    end

    it "returns :field for forester with organization" do
      user = create(:user, :forester)
      expect(user.access_level).to eq(:field)
    end

    it "returns :read_only for forester without organization" do
      user = create(:user, :forester, organization: nil)
      expect(user.access_level).to eq(:read_only)
    end

    it "returns :read_only for subscriber" do
      user = create(:user, :subscriber)
      expect(user.access_level).to eq(:read_only)
    end

    it "returns :system for super_admin regardless of organization" do
      user = create(:user, :super_admin, organization: nil)
      expect(user.access_level).to eq(:system)
    end
  end

  # --- #super_admin? ---

  describe "#super_admin?" do
    it "returns true for super_admin role" do
      expect(build(:user, :super_admin).super_admin?).to be true
    end

    it "returns false for admin role" do
      expect(build(:user, :admin).super_admin?).to be false
    end

    it "returns false for subscriber role" do
      expect(build(:user, :subscriber).super_admin?).to be false
    end
  end

  # --- #organization_admin? ---

  describe "#organization_admin?" do
    it "returns true for admin with organization" do
      user = create(:user, :admin)
      expect(user.organization_admin?).to be true
    end

    it "returns false for admin without organization" do
      user = create(:user, :admin, organization: nil)
      expect(user.organization_admin?).to be false
    end

    it "returns false for super_admin (not scoped to organization)" do
      user = create(:user, :super_admin)
      expect(user.organization_admin?).to be false
    end

    it "returns false for forester even with organization" do
      user = create(:user, :forester)
      expect(user.organization_admin?).to be false
    end

    it "returns false for subscriber" do
      user = create(:user, :subscriber)
      expect(user.organization_admin?).to be false
    end
  end

  # --- #touch_visit! ---

  describe "#touch_visit!" do
    it "updates last_seen_at when nil" do
      user = create(:user)
      user.update_columns(last_seen_at: nil)

      user.touch_visit!
      user.reload

      expect(user.last_seen_at).not_to be_nil
    end

    it "updates last_seen_at when stale (older than 5 minutes)" do
      user = create(:user)
      user.update_columns(last_seen_at: 10.minutes.ago)

      travel_to Time.current do
        user.touch_visit!
        user.reload

        expect(user.last_seen_at).to be_within(1.second).of(Time.current)
      end
    end

    it "skips update when last_seen_at is recent (within 5 minutes)" do
      user = create(:user)
      recent_time = 2.minutes.ago
      user.update_columns(last_seen_at: recent_time)

      user.touch_visit!
      user.reload

      expect(user.last_seen_at).to be_within(1.second).of(recent_time)
    end
  end

  # --- .oracle_executioner ---

  describe ".oracle_executioner" do
    it "returns user with oracle email" do
      oracle = create(:user, email_address: "oracle.executioner@system.silkennet.com")
      expect(described_class.oracle_executioner).to eq(oracle)
    end

    it "returns nil when oracle does not exist" do
      expect(described_class.oracle_executioner).to be_nil
    end
  end

  # --- СКОУПИ ---

  describe ".active_foresters" do
    it "includes foresters seen within the last hour" do
      user = create(:user, :forester)
      user.update_columns(last_seen_at: 30.minutes.ago)
      expect(described_class.active_foresters).to include(user)
    end

    it "excludes foresters not seen within the last hour" do
      user = create(:user, :forester)
      user.update_columns(last_seen_at: 2.hours.ago)
      expect(described_class.active_foresters).not_to include(user)
    end

    it "excludes non-foresters even if recently seen" do
      user = create(:user, :admin)
      user.update_columns(last_seen_at: 5.minutes.ago)
      expect(described_class.active_foresters).not_to include(user)
    end
  end

  describe ".mfa_enabled" do
    it "includes users with otp_required_for_login true" do
      user = create(:user, otp_required_for_login: true)
      expect(described_class.mfa_enabled).to include(user)
    end

    it "excludes users with otp_required_for_login false" do
      user = create(:user, otp_required_for_login: false)
      expect(described_class.mfa_enabled).not_to include(user)
    end
  end

  # --- MFA / TOTP (Zone 4: Security) ---

  describe "#mfa_enabled?" do
    it "returns true when otp_required_for_login is true" do
      user = build(:user, otp_required_for_login: true)
      expect(user.mfa_enabled?).to be true
    end

    it "returns false when otp_required_for_login is false" do
      user = build(:user, otp_required_for_login: false)
      expect(user.mfa_enabled?).to be false
    end

    it "defaults to false for new users" do
      user = build(:user)
      expect(user.mfa_enabled?).to be false
    end
  end

  # [S6.21] TOTP-перевірка з анти-replay: `after:` персиститься на успіху.
  describe "#verify_totp!" do
    let(:user) { create(:user, otp_secret: ROTP::Base32.random) }

    it "accepts the current code and stamps otp_last_used_at" do
      expect(user.verify_totp!(ROTP::TOTP.new(user.otp_secret).now)).to be(true)
      expect(user.reload.otp_last_used_at).to be_present
    end

    it "rejects a wrong code" do
      expect(user.verify_totp!("000000")).to be(false)
    end

    # Перехоплений код не дає другого входу всередині 30-с вікна.
    it "rejects the SAME code replayed after a success" do
      code = ROTP::TOTP.new(user.otp_secret).now
      expect(user.verify_totp!(code)).to be(true)
      expect(user.verify_totp!(code)).to be(false)
    end

    it "tolerates whitespace the authenticator UI encourages" do
      code = ROTP::TOTP.new(user.otp_secret).now
      expect(user.verify_totp!("#{code[0, 3]} #{code[3, 3]}")).to be(true)
    end

    it "fails closed on a blank secret" do
      bare = create(:user)
      expect(bare.verify_totp!("123456")).to be(false)
      # Той самий гард на URI: без секрета немає що кодувати в QR.
      expect(bare.otp_provisioning_uri).to be_nil
    end
  end

  describe "#provision_otp_secret!" do
    it "rotates the secret on every call — an abandoned setup leaves no stale secret" do
      user = create(:user)
      user.provision_otp_secret!
      first = user.otp_secret
      user.provision_otp_secret!

      expect(user.otp_secret).to be_present
      expect(user.otp_secret).not_to eq(first)
    end
  end

  describe "#generate_recovery_codes!" do
    it "generates 10 recovery codes" do
      user = create(:user)
      codes = user.generate_recovery_codes!
      expect(codes).to be_an(Array)
      expect(codes.size).to eq(10)
    end

    it "stores codes as JSON in recovery_codes field" do
      user = create(:user)
      codes = user.generate_recovery_codes!
      user.reload
      expect(JSON.parse(user.recovery_codes)).to eq(codes)
    end

    it "generates unique codes each time" do
      user = create(:user)
      first_set = user.generate_recovery_codes!
      second_set = user.generate_recovery_codes!
      expect(first_set).not_to eq(second_set)
    end
  end

  # База, її копія й дамп не мусять відчиняти двері: секрет 2FA був зашифрований, а запасні коди поруч — ні.
  it "keeps recovery codes unreadable in the database" do
    user = create(:user)
    codes = user.generate_recovery_codes!

    stored = described_class.connection.select_value(
      described_class.where(id: user.id).select("recovery_codes::text AS stored").to_sql
    )

    expect(stored).to be_present
    codes.each { |code| expect(stored).not_to include(code) }
    expect(user.reload.parsed_recovery_codes).to eq(codes)
  end

  describe "#recovery_codes_remaining" do
    it "returns 0 when no recovery codes are set" do
      user = build(:user, recovery_codes: nil)
      expect(user.recovery_codes_remaining).to eq(0)
    end

    it "returns the number of remaining codes" do
      user = create(:user)
      user.generate_recovery_codes!
      expect(user.recovery_codes_remaining).to eq(10)
    end

    it "returns 0 for malformed JSON" do
      user = build(:user, recovery_codes: "not-json")
      expect(user.recovery_codes_remaining).to eq(0)
    end
  end

  describe "#consume_recovery_code!" do
    it "removes a valid recovery code and returns true" do
      user = create(:user)
      codes = user.generate_recovery_codes!

      expect(user.consume_recovery_code!(codes.first)).to be true
      expect(user.recovery_codes_remaining).to eq(9)
    end

    it "returns false for an invalid code" do
      user = create(:user)
      user.generate_recovery_codes!

      expect(user.consume_recovery_code!("invalid-code")).to be false
      expect(user.recovery_codes_remaining).to eq(10)
    end

    it "cannot reuse a consumed code" do
      user = create(:user)
      codes = user.generate_recovery_codes!
      code = codes.first

      user.consume_recovery_code!(code)
      expect(user.consume_recovery_code!(code)).to be false
    end

    it "returns false when no recovery codes are set" do
      user = create(:user, recovery_codes: nil)
      expect(user.consume_recovery_code!("anything")).to be false
    end
  end

  # Два входи в одну мить. Зʼєднання справжні й окремі: транзакційні фікстури ділять одне на всі потоки, і гонка там
  # неможлива на будь-якій реалізації. Тому без транзакції — і з прибиранням за собою.
  describe "one-time codes under two sign-ins at once" do
    self.use_transactional_tests = false

    let!(:user) { create(:user, organization: nil, otp_secret: ROTP::Base32.random) }

    after { described_class.where(id: user.id).delete_all }

    def at_once(*codes)
      barrier = Concurrent::CyclicBarrier.new(codes.size)
      codes.map { |code|
        Thread.new do
          described_class.connection_pool.with_connection do
            rival = described_class.find(user.id)
            barrier.wait(5)
            yield rival, code
          end
        end
      }.map(&:value)
    end

    it "accepts one TOTP code once" do
      code = ROTP::TOTP.new(user.otp_secret).now

      expect(at_once(code, code) { |rival, c| rival.verify_totp!(c) }).to contain_exactly(true, false)
    end

    it "accepts one recovery code once" do
      code = user.generate_recovery_codes!.first

      expect(at_once(code, code) { |rival, c| rival.consume_recovery_code!(c) }).to contain_exactly(true, false)
    end

    it "burns both of two different recovery codes" do
      codes = user.generate_recovery_codes!.first(2)

      at_once(*codes) { |rival, c| rival.consume_recovery_code!(c) }

      expect(user.reload.parsed_recovery_codes).not_to include(*codes)
    end
  end

  # --- АСОЦІАЦІЇ ---

  describe "associations" do
    it "belongs to organization optionally" do
      user = build(:user, organization: nil)
      expect(user).to be_valid
    end

    it "has many sessions" do
      assoc = described_class.reflect_on_association(:sessions)
      expect(assoc.macro).to eq(:has_many)
      expect(assoc.options[:dependent]).to eq(:destroy)
    end

    it "has many maintenance_records with restrict" do
      assoc = described_class.reflect_on_association(:maintenance_records)
      expect(assoc.macro).to eq(:has_many)
      expect(assoc.options[:dependent]).to eq(:restrict_with_error)
    end

    it "has many audit_logs with restrict" do
      assoc = described_class.reflect_on_association(:audit_logs)
      expect(assoc.macro).to eq(:has_many)
      expect(assoc.options[:dependent]).to eq(:restrict_with_error)
    end
  end

  describe "generates_token_for branches" do
    let(:user) { create(:user, password: "password12345") }

    it "generates password_reset token using password_salt" do
      token = user.generate_token_for(:password_reset)
      expect(token).to be_present
      found = described_class.find_by_token_for(:password_reset, token)
      expect(found).to eq(user)
    end

    it "invalidates password_reset token after password change" do
      token = user.generate_token_for(:password_reset)
      user.update!(password: "new_password_12345")
      found = described_class.find_by_token_for(:password_reset, token)
      expect(found).to be_nil
    end
  end

  describe "token generation" do
    context "when user has a password_salt" do
      it "generates a password_reset token" do
        user = create(:user)
        token = user.generate_token_for(:password_reset)
        expect(token).to be_present
        expect(described_class.find_by_token_for(:password_reset, token)).to eq(user)
      end

      it "generates an api_access token" do
        user = create(:user)
        token = user.generate_token_for(:api_access)
        expect(token).to be_present
        expect(described_class.find_by_token_for(:api_access, token)).to eq(user)
      end
    end

    context "when password_salt is nil" do
      it "generates a password_reset token even with nil salt" do
        user = create(:user)
        allow(user).to receive(:password_salt).and_return(nil)
        token = user.generate_token_for(:password_reset)
        expect(token).to be_present
      end

      # [SEC.16] Дзеркало для машинного purpose: обидва прив'язані до тієї самої
      # солі, тож і вироджуються однаково. Пін тут не косметичний — він фіксує,
      # що поява `:m2m_access` НЕ завела другої поведінки на порожній солі.
      it "generates an m2m_access token even with nil salt" do
        user = create(:user)
        allow(user).to receive(:password_salt).and_return(nil)

        expect(user.generate_token_for(:m2m_access)).to be_present
      end
    end

    # [SEC.16] Purposes ізольовані КРИПТОГРАФІЧНО — і саме на цьому стоїть увесь
    # scope-фікс: якби машинний токен резолвився як людський, allowlist був би
    # декорацією. Пін тримає обидва напрямки.
    it "does not let one token purpose resolve as another" do
      user = create(:user)

      expect(described_class.find_by_token_for(:api_access, user.generate_token_for(:m2m_access))).to be_nil
      expect(described_class.find_by_token_for(:m2m_access, user.generate_token_for(:api_access))).to be_nil
    end
  end

  # Сокет звіряють лише в мить підключення, тож нового пароля він сам не помітить. Шлях тут — консольний: рядків входу він
  # не нищить, на відміну від трьох у застосунку. Що гасне після решти подій — `credential_revocation_matrix_spec`.
  describe "open sockets on a new password" do
    let(:user) { create(:user) }
    let!(:login) { create(:session, user: user) }
    let(:channel) { "action_cable/#{login.to_gid_param}" }

    it "closes them, and only then" do
      expect { user.update!(first_name: "Olena") }.not_to have_broadcasted_to(channel)
      expect { user.update!(password: "brand-new-password-123") }
        .to have_broadcasted_to(channel).with(type: "disconnect", reconnect: false)
    end

    # Після коміту `saved_change_to_*` памʼятає лише останнє збереження транзакції.
    it "closes them when the same transaction saves the person again" do
      expect {
        described_class.transaction do
          user.update!(password: "brand-new-password-123")
          user.update!(first_name: "Olena")
        end
      }.to have_broadcasted_to(channel).with(type: "disconnect", reconnect: false)
    end

    it "closes the ones opened since this very object last looked" do
      user.sessions.load
      later = create(:session, user: described_class.find(user.id))

      expect { user.update!(password: "brand-new-password-123") }.to have_broadcasted_to("action_cable/#{later.to_gid_param}")
    end
  end

  # Що гасне після перенесення — `credential_revocation_matrix_spec`. Тут — чого матриця не бачить: вона робить кожну подію
  # один раз, свіжим обʼєктом і при живому Redis.
  describe "logins on a transfer" do
    let(:old_home) { create(:organization) }
    let(:person)   { create(:user, :forester, organization: old_home) }

    def new_login = create(:session, user: described_class.find(person.id))

    # Оператор помилився організацією, людина тим часом увійшла наново, і він виправляє тим самим обʼєктом.
    it "end every time, even when one object is moved twice" do
      logins = Array.new(2) { new_login.tap { person.update!(organization: create(:organization)) } }

      expect(Session.where(id: logins)).to be_empty
    end

    # Вкладка, що спала, з новим входом підключилась би знову — на імена стрімів старої організації.
    it "take the old organization's stream address with them, so a new login cannot revive an old tab" do
      expect { person.update!(organization: create(:organization)) }.to change { TurboStreams::Name.org(:telemetry, old_home.reload) }
    end

    # Журнал іде через Redis, і рядок про роль теж: виняток до оператора дійде, але вже після всього, що замикає людину.
    it "are cut off even while the audit queue is down" do
      create(:user, :super_admin, email_address: described_class::ORACLE_EXECUTIONER_EMAIL)
      login = new_login
      allow(AuditLogWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      expect {
        expect { person.update!(role: :admin, organization: create(:organization)) }.to raise_error(RedisClient::CannotConnectError)
      }.to have_broadcasted_to("action_cable/#{login.to_gid_param}").with(type: "disconnect", reconnect: false)
      expect(old_home.reload.stream_epoch).to eq(2)
    end
  end

  # [E.20] Виконавця, який тривоги вже не бачить чи не має права відпустити, посунути нікому: колезі вона відповідає
  # «вже взяв інший».
  describe "active alerts the person has taken" do
    let(:organization) { create(:organization) }
    let(:cluster) { create(:cluster, organization: organization) }

    def taken_by(person, **attributes)
      create(:ews_alert, cluster: cluster, tree: create(:tree, cluster: cluster), assignee: person, assigned_at: 1.hour.ago, **attributes)
    end

    {
      "is moved to another organization" => [ :forester, -> { organization }, -> { { organization: create(:organization) } } ],
      "is no longer a super_admin of someone else's forest" => [ :super_admin, -> { create(:organization) }, -> { { role: :admin } } ],
      "becomes a reader" => [ :forester, -> { organization }, -> { { role: :subscriber } } ]
    }.each do |event, (role, home, change)|
      it "go back to nobody when the person #{event}, and closed ones remember them" do
        person = create(:user, role, organization: instance_exec(&home))
        active = taken_by(person)
        closed = taken_by(person, status: :resolved)

        person.update!(instance_exec(&change))

        expect(active.reload).to have_attributes(assigned_to_id: nil, assigned_at: nil)
        expect(active.claim!(create(:user, :forester, organization: organization))).to be(true)
        expect(closed.reload.assignee).to eq(person)
      end
    end

    {
      "a forester who became an admin" => [ :forester, -> { { role: :admin } } ],
      "a super_admin who stays in this very organization" => [ :super_admin, -> { { role: :forester } } ],
      "a super_admin who changed homes" => [ :super_admin, -> { { organization: create(:organization) } } ]
    }.each do |who, (role, change)|
      it "stay with #{who}: they can still act on them" do
        person = create(:user, role, organization: organization)
        active = taken_by(person)

        expect { person.update!(instance_exec(&change)) }.not_to change { active.reload.attributes }
        expect(active.assignee).to eq(person)
      end
    end

    it "tell the open pages, as `release!` does" do
      forester = create(:user, :forester, organization: organization)
      taken_by(forester)
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to)

      forester.update!(organization: create(:organization))

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(TurboStreams::Name.org(:alerts, organization))
    end
  end

  # [SEC.16] Дім салт-стемпа сесії; звіряє його `Session.from_cookie`.
  describe "#session_salt_matches? (cookie ⟷ чинний пароль)" do
    let(:user) { create(:user) }

    it "accepts the stamp its own writer produces" do
      expect(user.session_salt_matches?(user.session_salt_stamp)).to be true
    end

    it "rejects a stamp from a different password" do
      expect(user.session_salt_matches?("0" * described_class::SESSION_STAMP_LENGTH)).to be false
    end

    it "rejects a stamp that went stale after a password change" do
      stale = user.session_salt_stamp
      user.update!(password: "brand-new-password-123", password_confirmation: "brand-new-password-123")

      expect(user.reload.session_salt_matches?(stale)).to be false
    end

    # 🔴 Ядро пункту, і воно НЕ про досяжність: попередня форма звірки
    # (`session[:ps].to_s == user.password_salt.to_s.last(10)`) для користувача
    # без `password_digest` згортала ОБИДВА боки в `""`, тобто повертала true —
    # fail-OPEN. Сьогодні такого
    # користувача створити не можна (`password can't be blank`), тому пін іде
    # через стаб: він стереже не наявний шлях, а ФОРМУ. ⚠️ Тригером тут доти
    # звався «перший passwordless/OAuth-вхід» — той тригер НЕ НАСТАНЕ (ARCH.69:
    # OAuth як спосіб входу ⚫ won't-do, шар знято під корінь). Живий писач
    # стану рівно один — `Gdpr::AnonymizeUserService` (той самий запис ставить
    # tombstone-пошту й нищить сесії), і саме проти нього ця форма й стереже.
    context "when the account has no password at all (fail-CLOSED)" do
      before { allow(user).to receive(:password_salt).and_return(nil) }

      it "produces no stamp to compare against" do
        expect(user.session_salt_stamp).to be_nil
      end

      it "refuses an empty stamp instead of matching it" do
        expect(user.session_salt_matches?("")).to be false
      end

      it "refuses a nil stamp instead of matching it" do
        expect(user.session_salt_matches?(nil)).to be false
      end
    end
  end

  # [ARCH.57] Зміна ролі → audit-ланцюг (model-layer ловить і console-шлях).
  # [SEC.18 форма B] Ключ субʼєкта для crypto-shredding журналу.
  describe "#audit_pii_key! [SEC.18]" do
    it "is born lazily, is a 256-bit key, stays put on repeat calls and is encrypted at rest" do
      user = create(:user)
      expect(user.audit_pii_key).to be_nil

      key = user.audit_pii_key!

      expect(Base64.strict_decode64(key).bytesize).to eq(32)
      expect(user.audit_pii_key!).to eq(key)
      expect(user).not_to be_changed
      expect(user.reload.audit_pii_key).to eq(key)
      expect(user.audit_pii_key_before_type_cast).not_to include(key)
    end

    # 🔴 Пін гонки: два перші записи інакше видали б ДВА ключі, і другий мовчки
    # «стер» би рядок, запечатаний першим. `stale` — той самий субʼєкт, завантажений
    # ДО ключа, тобто рівно той, хто програє умовний UPDATE.
    it "makes a racer that lost the conditional write adopt the winner's key, never mint a second" do
      user = create(:user)
      stale = described_class.find(user.id)
      winner = user.audit_pii_key!

      expect(stale.audit_pii_key!).to eq(winner)
      expect(user.reload.audit_pii_key).to eq(winner)
    end
  end

  describe "role-change audit-trail [ARCH.57]" do
    let!(:oracle) do
      create(:user, :super_admin, email_address: "oracle.executioner@system.silkennet.com",
                                  first_name: "Oracle", last_name: "Executioner")
    end

    it "audits a role change" do
      user = create(:user, role: :subscriber)

      expect { user.update!(role: :admin) }.to change { AuditLogWorker.jobs.size }.by(1)

      job = AuditLogWorker.jobs.last
      attrs = job["args"].first
      expect(attrs["action"]).to eq("user_role_changed")
      expect(attrs["metadata"]).to include("from" => "subscriber", "to" => "admin")
    end

    it "does not audit non-role updates" do
      user = create(:user, role: :subscriber)

      expect { user.update!(first_name: "Нове") }.not_to change { AuditLogWorker.jobs.size }
    end
  end

  # Рядок журналу не переписується, тож номера іншої організації в ньому немає [SEC.36]: адміністратор однієї не мусить
  # дізнаватись про другу.
  describe "transfer audit-trail [ARCH.57]" do
    let(:old_home) { create(:organization) }
    let(:new_home) { create(:organization) }
    let(:person) { create(:user, :forester, organization: old_home) }

    before { create(:user, :super_admin, email_address: described_class::ORACLE_EXECUTIONER_EMAIL) }

    def trail
      AuditLogWorker.jobs.map { |job| job["args"].first.values_at("action", "organization_id", "auditable_id", "metadata") }
    end

    # Стара організація ще й кидає адресу своїх стрімів.
    def abandoned = [ "stream_epoch_rotated", old_home.id, old_home.id, { "from" => 1, "to" => 2 } ]

    it "leaves a row in the journal of each organization, naming neither to the other" do
      person.update!(organization: new_home)

      expect(trail).to contain_exactly(abandoned, [ "user_left_organization", old_home.id, person.id, {} ],
                                       [ "user_joined_organization", new_home.id, person.id, {} ])
    end

    # Після коміту `saved_change_to_*` памʼятає лише останнє збереження транзакції.
    it "keeps the rows when the same transaction saves the person again" do
      described_class.transaction do
        person.update!(organization: new_home, role: :admin)
        person.update!(first_name: "Olena")
      end

      expect(trail.map(&:first)).to include("user_left_organization", "user_joined_organization", "user_role_changed")
    end

    it "leaves one row when there is no other organization" do
      person.update!(organization: nil)
      person.update!(organization: new_home)

      expect(trail).to eq([ abandoned, [ "user_left_organization", old_home.id, person.id, {} ],
                            [ "user_joined_organization", new_home.id, person.id, {} ] ])
    end

    # Стирання має власний рядок — `user_anonymized`.
    it "stays silent on erasure" do
      Gdpr::AnonymizeUserService.call(person)

      expect(trail).to be_empty
    end
  end
end
