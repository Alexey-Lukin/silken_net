# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe FactoryFlashing::CommandBuilder do
  let(:tree)    { create(:tree) }
  let(:gateway) { create(:gateway) }

  # Deterministic fixtures so the golden-vector assertions stay stable.
  let(:aes_lora_hex) { "0123456789ABCDEF0123456789ABCDEF" }                                # 16 bytes
  let(:aes_coap_hex) { "F" * 64 }                                                          # 32 bytes
  let(:k_seed_hex)   { "00112233445566778899AABBCCDDEEFF" + "FFEEDDCCBBAA99887766554433221100" }
  let(:seal_pub_hex)    { "A1B2C3D4E5F60718293A4B5C6D7E8F90" + "0F1E2D3C4B5A69788796A5B4C3D2E1F0" }
  # [FW.2 (в)] Cluster control-plane ключ (KEYB): Tree → KEYB-слот, Gateway → її KEYL
  let(:bcast_hex)    { "B0B1B2B3C0C1C2C3D0D1D2D3E0E1E2E3" }                                # 16 bytes

  describe "Гілка A — Tree" do
    subject(:commands) do
      described_class.new(
        session: session,
        device: tree,
        aes_key_hex: aes_lora_hex,
        lorenz_seed_hex: k_seed_hex,
        ota_seal_pub_hex: seal_pub_hex,
        bcast_key_hex: bcast_hex
      ).commands
    end

    let(:session) { build(:provisioning_session, gilka: "A", rdp_level: 1) }

    # Golden-транскрипт атомарний (один eq-масив = повний фабричний контракт) —
    # різати на шматки шкідливо для читабельності діфа при зміні layout'у.
    # Обидві сторінки тими самими словами firmware/test/test_soldier_logic.c віддає
    # справжньому читачеві (common/flash_keys.h). Міняєш тут → міняй там.
    it "reads the UID, erases the key pages, writes KEYL·LSED and KPUB·KEYB as whole doublewords, then IWDG and RDP" do
      expect(commands).to eq([
        # [FW.54] SWD-read кремнієвого паспорта — wrong-board guard (Session)
        "STM32_Programmer_CLI -c port=SWD mode=UR -r32 0x1FFF7590 12 -r32 0x0803E000 4 -r32 0x0803F800 20",
        # `-w32` не стирає — re-flash без цього рядка впав би на першому ж записі
        "STM32_Programmer_CLI -c port=SWD mode=UR -e 124 125",
        # стор. 124: KEYL magic + 4 AES words, LSED magic + 8 K_seed words —
        # 14 слів = рівно 7 doubleword'ів
        "STM32_Programmer_CLI -c port=SWD mode=UR -w32 0x0803E000 " \
        "0x4B45594C 0x01234567 0x89ABCDEF 0x01234567 0x89ABCDEF " \
        "0x4C534544 0x00112233 0x44556677 0x8899AABB 0xCCDDEEFF 0xFFEEDDCC 0xBBAA9988 0x77665544 0x33221100",
        # стор. 125: [FW.23] KPUB magic + 8 слів публічного ключа печатки (розкладка
        # дзеркалить Load_Ota_Seal_Pubkey) + стерте слово до кінця doubleword'а; [FW.2 (в)]
        # KEYB magic + 4 broadcast words зі старту +40 + ще одне стерте слово
        "STM32_Programmer_CLI -c port=SWD mode=UR -w32 0x0803E800 " \
        "0x4B505542 0xA1B2C3D4 0xE5F60718 0x293A4B5C 0x6D7E8F90 0x0F1E2D3C 0x4B5A6978 0x8796A5B4 0xC3D2E1F0 0xFFFFFFFF " \
        "0x4B455942 0xB0B1B2B3 0xC0C1C2C3 0xD0D1D2D3 0xE0E1E2E3 0xFFFFFFFF",
        # [SEC.15] пес заморожений у STOP2/STANDBY — ДО RDP (03_01 §1.10)
        "STM32_Programmer_CLI -c port=SWD mode=UR -ob IWDG_SW=1 IWDG_STOP=0 IWDG_STDBY=0",
        "STM32_Programmer_CLI -c port=SWD mode=UR -ob RDP=0xBB"
      ])
    end

    # [FW.17] Re-provision: свіжий журнал Flash-KV (0x15 + якір FC 0x14, SEC.41) і стирання ОБОХ його
    # сторінок — сусідка з вищою seq інакше перемогла б при Mount (03_05 §3.8).
    it "erases both journal pages and writes the fresh journal page on a re-provision" do
      commands = described_class.new(
        session: session, device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex,
        ota_seal_pub_hex: seal_pub_hex, bcast_key_hex: bcast_hex,
        kv_journal_words: FactoryFlashing::FlashKvImage.words(ota_hiwater: 0x2A)
      ).flash_commands

      expect(commands.first).to eq("STM32_Programmer_CLI -c port=SWD mode=UR -e 122 123 124 125 126")
      expect(commands).to include(
        "STM32_Programmer_CLI -c port=SWD mode=UR -w32 0x0803D000 " \
        "0x0001FDE5 0x534B5631 0x00010F2E 0x46494E49 0x15A556DE 0x0000002A 0x14A513D8 0x00000001"
      )
      expect(commands.grep(/-w32 0x0803D8/)).to be_empty # стор. 123 лише стирається
    end

    it "refuses a journal image for a Queen — the re-provision form is Tree-only" do
      expect {
        described_class.new(session: session, device: gateway, aes_key_hex: aes_coap_hex, bcast_key_hex: bcast_hex,
                            kv_journal_words: FactoryFlashing::FlashKvImage.words(ota_hiwater: 1))
      }.to raise_error(ArgumentError, /Tree-only/)
    end

    it "refuses Gilka A without bcast_key_hex — Солдат CCM-ери глухне до downlink'а (FW.2 (в))" do
      expect {
        described_class.new(
          session: session,
          device: tree,
          aes_key_hex: aes_lora_hex,
          lorenz_seed_hex: k_seed_hex,
          ota_seal_pub_hex: seal_pub_hex
        )
      }.to raise_error(ArgumentError, /bcast_key_hex/)
    end

    # Шов фабрика → Flash → прошивка (FW.30 BE-слова): золотий ключ печатки, деривований
    # OtaSealKeyService, іде рівно тими словами, які firmware/test/test_ota_seal.c розпаковує
    # в той самий ключ і ним перевіряє Ruby-печатку. Міняєш тут → перегенеруй там.
    it "writes the golden OTA seal public key as the KPUB words the firmware unpacks" do
      golden_pub = OtaSealKeyService.public_key_hex_for("cluster-golden-1", master_key: "silken-fw23-golden-master-key")
      commands = described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex,
                                     ota_seal_pub_hex: golden_pub, bcast_key_hex: bcast_hex).commands

      expect(commands).to include(a_string_including(
        "-w32 0x0803E800 0x4B505542 0x90B7DBB7 0x47630A9E 0x2DDE9AE8 0x6C2B28B3 0xF43421C5 0x53C6196A 0xB5F61FD6 0x732FC146 "
      ))
    end

    it "refuses a Tree without ota_seal_pub_hex — інакше OTA вічно fail-closed (FW.23)" do
      expect {
        described_class.new(
          session: session,
          device: tree,
          aes_key_hex: aes_lora_hex,
          lorenz_seed_hex: k_seed_hex,
          bcast_key_hex: bcast_hex
        )
      }.to raise_error(ArgumentError, /ota_seal_pub_hex/)
    end

    it "emits rdp_level=0 as the L0 byte — the number 0 would lock L1" do
      session.rdp_level = 0
      expect(commands.last).to eq("STM32_Programmer_CLI -c port=SWD mode=UR -ob RDP=0xAA")
    end

    it "maps every RDP level the session accepts (a level without a byte fails here, not at the factory)" do
      expect(described_class::RDP_OPTION_BYTE.keys).to match_array(ProvisioningSession::RDP_LEVELS)
    end
  end

  describe "Гілка A — Gateway" do
    subject(:commands) do
      described_class.new(
        session: session,
        device: gateway,
        aes_key_hex: aes_coap_hex,
        bcast_key_hex: bcast_hex
      ).commands
    end

    let(:session) { build(:provisioning_session, gilka: "A", rdp_level: 1) }

    it "writes KEYC magic + 8 AES-256 words at FLASH_COAP_KEY_ADDR" do
      expect(commands.first).to eq("STM32_Programmer_CLI -c port=SWD mode=UR -r32 0x1FFF7590 12 -r32 0x0803E000 4 -r32 0x0803F800 20")
      expect(flash_image(commands)[0x0803E040]).to eq("0x4B455943")
      # KEYL(broadcast, 5) + стерте слово · KEYC(9) + стерте слово — FW.2 (в) · QUID(5) + стерте слово
      expect(flash_image(commands).keys).to eq((0x0803E000...0x0803E018).step(4).to_a +
                                               (0x0803E040...0x0803E068).step(4).to_a +
                                               (0x0803F800...0x0803F818).step(4).to_a)
      expect(commands.last).to eq("STM32_Programmer_CLI -c port=SWD mode=UR -ob RDP=0xBB")
    end

    it "writes KEYL slot with the BROADCAST value — фікс фабричної цегли (FW.2 (в))" do
      # До 2026-07-03 Gateway KEYL не писався взагалі → Queen Load_AES_Key()
      # без magic = Error_Handler → reset-петля на першому boot.
      expect(flash_image(commands).values_at(0x0803E000, 0x0803E004)).to eq(%w[0x4B45594C 0xB0B1B2B3])
    end

    # [SEC.3] Ім'я Королеви на стор. 127: до 2026-12-24 завод його не писав, тож прошита ним
    # Королева говорила б як `UNPROV-…`, і бекенд викидав би кожен її батч після 2.04.
    # Ті самі слова firmware/test/test_queen_logic.c віддає справжньому читачеві
    # (queen/queen_uid.h) і дістає ім'я назад. Міняєш тут → міняй там.
    it "writes the golden Queen UID as the words the firmware reads back byte by byte" do
      gateway.update!(uid: "SNET-Q-0000000A")

      expect(flash_image(commands).select { |addr, _| addr >= 0x0803F800 }).to eq(
        0x0803F800 => "0x51554944", 0x0803F804 => "0x454E530F", 0x0803F808 => "0x2D512D54",
        0x0803F80C => "0x30303030", 0x0803F810 => "0x41303030", 0x0803F814 => "0xFFFFFFFF"
      )
    end

    it "writes that UID to the address the firmware reads it from" do
      main_c = File.read(Rails.root.join("firmware/queen/main.c"))

      expect(main_c[/#define\s+QUEEN_UID_FLASH_ADDR\s+(0x\h+)UL/, 1]).to eq(described_class::FLASH_QUEEN_UID_ADDR)
    end

    it "refuses Gilka A Gateway without bcast_key_hex — інакше Королева цеглиться на boot" do
      expect {
        described_class.new(session: session, device: gateway, aes_key_hex: aes_coap_hex)
      }.to raise_error(ArgumentError, /bcast_key_hex/)
    end

    it "does NOT write the Lorenz K_seed slot (gateway has no Lorenz attractor)" do
      expect(commands).to all(satisfy { |c| !c.include?("0x4C534544") })
    end

    it "skips the EDSK slot when ed25519_seed_hex is absent (Queen стає L0)" do
      expect(commands).to all(satisfy { |c| !c.include?("0x4544534B") })
    end
  end

  # [L1 QATT] Голос Королеви — сім'я Ed25519 у Protected Flash (05_02 ladder L1). Сторінка 124
  # цими словами стоїть і в firmware/test/test_queen_logic.c. Міняєш тут → міняй там.
  describe "Гілка A — Gateway з ed25519_seed_hex" do
    subject(:commands) do
      described_class.new(
        session: session,
        device: gateway,
        aes_key_hex: aes_coap_hex,
        ed25519_seed_hex: ed25519_seed_hex,
        bcast_key_hex: bcast_hex
      ).commands
    end

    let(:session) { build(:provisioning_session, gilka: "A", rdp_level: 1) }
    let(:ed25519_seed_hex) { "53494C4B454E2D4E45542D4C312D514154542D474F4C44454E2D534545442121" }

    it "writes EDSK magic + 8 seed words right after the KEYC block" do
      image = flash_image(commands)
      expect(image[0x0803E064]).to eq("0x4544534B")
      # KEYL-broadcast (5) + стерте слово + KEYC (9) + EDSK (9): KEYC·EDSK
      # закінчуються рівно на межі doubleword'а — FW.2 (в); + QUID (5) зі стертим словом
      expect(image.size).to eq(30)
      # перше seed-слово BE — firmware розгортає word→BE-байти (FW.30-конвенція)
      expect(image[0x0803E068]).to eq("0x53494C4B")
    end

    it "rejects ed25519_seed_hex on a Tree (Gateway-only slot)" do
      expect {
        described_class.new(
          session: session, device: tree,
          aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex,
          ed25519_seed_hex: ed25519_seed_hex, bcast_key_hex: bcast_hex
        )
      }.to raise_error(ArgumentError, /Gateway-only/)
    end

    it "rejects a non-64-hex seed" do
      expect {
        described_class.new(
          session: session, device: gateway,
          aes_key_hex: aes_coap_hex, ed25519_seed_hex: "BEEF",
          bcast_key_hex: bcast_hex
        )
      }.to raise_error(ArgumentError, /64 hex/)
    end

    it "rejects a 64-char but non-hex seed" do
      expect {
        described_class.new(
          session: session, device: gateway,
          aes_key_hex: aes_coap_hex, ed25519_seed_hex: "Z" * 64,
          bcast_key_hex: bcast_hex
        )
      }.to raise_error(ArgumentError, /hexadecimal/)
    end
  end

  # [SE050-MIGRATION, ⚖️ делеговано 2026-09-27] Гілка B = Гілка A + identity-chip:
  # кожен Protected-Flash-ключ має MCU-споживача, тож SWD-транскрипт однаковий, а
  # SE-кроки (ідентичність) емітить SecureElementProvisioner окремо. Доти Гілка B
  # не писала жодного ключа — KEYL-less Солдат цеглився на першому boot.
  describe "Гілка B" do
    def commands_for(gilka, device:, aes_key_hex:, **keys)
      described_class.new(session: build(:provisioning_session, gilka: gilka, rdp_level: 1),
                          device: device, aes_key_hex: aes_key_hex, bcast_key_hex: bcast_hex, **keys).commands
    end

    it "writes the Tree the same Protected-Flash key set as Гілка A (KEYL · LSED · KPUB · KEYB)" do
      keys = { lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex }
      b = commands_for("B", device: tree, aes_key_hex: aes_lora_hex, **keys)

      expect(b).to eq(commands_for("A", device: tree, aes_key_hex: aes_lora_hex, **keys))
      expect(flash_image(b)[0x0803E000]).to eq("0x4B45594C") # KEYL magic
    end

    it "writes a Queen her KEYC too — SE-less, Гілка B is Гілка A for her" do
      b = commands_for("B", device: gateway, aes_key_hex: aes_coap_hex)

      expect(b).to eq(commands_for("A", device: gateway, aes_key_hex: aes_coap_hex))
      expect(flash_image(b)[0x0803E040]).to eq("0x4B455943") # KEYC magic
    end
  end

  # [SEC.15] LSI-пес лічить і в STOP2 (max ~32.7 с), тож без `IWDG_STOP=0` Солдат
  # ресетиться посеред кожного багатогодинного сну. Порядок несучий: на L2 option bytes
  # стають read-only, і незаморожений пес лишився б таким назавжди (03_05 §3.3).
  describe "IWDG-заморозка перед RDP" do
    let(:iwdg) { "STM32_Programmer_CLI -c port=SWD mode=UR -ob IWDG_SW=1 IWDG_STOP=0 IWDG_STDBY=0" }

    def transcript(device:, rdp_level:, **keys)
      described_class.new(session: build(:provisioning_session, gilka: "A", rdp_level: rdp_level),
                          device: device, bcast_key_hex: bcast_hex, **keys).commands
    end

    [ 0, 1 ].each do |level|
      it "Солдат на L#{level}: IWDG пишеться рівно раз і ДО RDP" do
        cmds = transcript(device: tree, rdp_level: level, aes_key_hex: aes_lora_hex,
                          lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex)

        expect(cmds.count(iwdg)).to eq(1)
        expect(cmds.index(iwdg)).to be < cmds.index { |c| c.include?("-ob RDP=") }
      end
    end

    # Королева в STOP2 не входить, тож STOP/STDBY-біти для неї інертні, а `IWDG_SW=1`
    # збігається з її `MX_IWDG_Init` — той самий крок коректний для обох типів.
    it "Королева теж: IWDG ДО RDP" do
      cmds = transcript(device: gateway, rdp_level: 1, aes_key_hex: aes_coap_hex)

      expect(cmds.index(iwdg)).to be < cmds.index { |c| c.include?("-ob RDP=") }
    end
  end

  # [SEC.3] Форма транскрипту — під CLI і кремній WL, а не під уявну сесію: кожен
  # рядок є окремим процесом (з'єднання між процесами не живе), а Flash приймає
  # лише цілий doubleword по стертому (`-w32` сам не стирає). Доти вирівняли лише
  # межу KPUB|KEYB — магія зі словом ключа й межа KEYL|LSED ділили doubleword.
  describe "форма запису Flash WL" do
    let(:voice_seed) { "53494C4B454E2D4E45542D4C312D514154542D474F4C44454E2D534545442121" }
    let(:transcripts) do
      transcript_for = lambda do |device, **keys|
        described_class.new(session: build(:provisioning_session, gilka: "A", rdp_level: 1),
                            device: device, bcast_key_hex: bcast_hex, **keys).commands
      end
      {
        tree:        transcript_for.call(tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex),
        queen:       transcript_for.call(gateway, aes_key_hex: aes_coap_hex),
        queen_voice: transcript_for.call(gateway, aes_key_hex: aes_coap_hex, ed25519_seed_hex: voice_seed)
      }
    end

    it "кожен рядок під'єднується сам — з'єднання між процесами CLI не живе" do
      transcripts.each_value do |cmds|
        expect(cmds).to all(start_with("STM32_Programmer_CLI -c port=SWD mode=UR "))
      end
    end

    # [SEC.3] Станція з кількома ST-LINK: кожен рядок підключається наново, а паспорт
    # звіряє лише перший — тож серійник мусить стояти в КОЖНОМУ, включно з паспортом.
    it "з серійником станції кожен рядок, від паспорта до RDP, тримає той самий зонд" do
      station_sn = "066DFF485550755187121832"
      bound = described_class.new(session: build(:provisioning_session, gilka: "A", rdp_level: 1),
                                  device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex,
                                  ota_seal_pub_hex: seal_pub_hex, bcast_key_hex: bcast_hex, probe_sn: station_sn).commands
      expect(bound).to all(start_with("STM32_Programmer_CLI -c port=SWD mode=UR sn=#{station_sn} "))
    end

    it "без серійника жоден рядок sn= не несе — однозондова станція як була" do
      transcripts.each_value { |cmds| expect(cmds.grep(/sn=/)).to be_empty }
    end

    it "серійник іде в argv через шелл, тож не-алфанумерика — відмова до першого рядка" do
      expect { described_class.preflight_commands(probe_sn: "X;rm -rf ~") }
        .to raise_error(ArgumentError, /alphanumeric/)
    end

    it "кожен зачеплений doubleword пишеться рівно раз і цілим" do
      transcripts.each_value do |cmds|
        writes = cmds.grep(/ -w32 /).map { |c| c.split(" -w32 ", 2).last.split }
        addrs  = writes.flat_map { |addr, *words| words.each_index.map { |i| Integer(addr, 16) + (4 * i) } }

        expect(addrs).to eq(addrs.uniq)
        expect(writes).to all(satisfy { |addr, *words| (Integer(addr, 16) % 8).zero? && words.size.even? })
      end
    end

    # Формат живе тут, редакція — в Executor (друк dry-run і персистоване повідомлення
    # помилки): пін звʼязує обидва, тож зміна форми `-w32` не вимикає редакцію мовчки.
    it "Executor.redact ховає кожне слово кожного ключа з кожного рядка" do
      key_words = [ aes_lora_hex, k_seed_hex, seal_pub_hex, bcast_hex, voice_seed ].flat_map { |hex| hex.scan(/.{8}/) }
      transcripts.each_value do |cmds|
        redacted = cmds.map { |c| FactoryFlashing::Executor.redact(c) }.join("\n").upcase
        expect(key_words.select { |w| redacted.include?(w) }).to be_empty
      end
    end

    it "стирає ДО запису рівно сторінки ключів — Королевину 125 (рантайм-OTA-SHA, FW.52) ніколи" do
      expect(transcripts[:tree].grep(/ -e /)).to eq([ "STM32_Programmer_CLI -c port=SWD mode=UR -e 124 125" ])
      expect(transcripts.values_at(:queen, :queen_voice).map { |c| c.grep(/ -e /) })
        .to all(eq([ "STM32_Programmer_CLI -c port=SWD mode=UR -e 124 127" ]))
      transcripts.each_value do |cmds|
        expect(cmds.index { |c| c.include?(" -e ") }).to be < cmds.index { |c| c.include?(" -w32 ") }
      end
    end
  end

  describe "validation" do
    let(:session) { build(:provisioning_session, gilka: "A") }

    it "rejects AES key that is not 32 or 64 hex chars" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: "ABC", lorenz_seed_hex: k_seed_hex)
      }.to raise_error(ArgumentError, /32 or 64 hex/)
    end

    it "rejects non-hex AES key" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: "Z" * 32, lorenz_seed_hex: k_seed_hex)
      }.to raise_error(ArgumentError, /hexadecimal/)
    end

    it "Tree requires K_seed of 64 hex" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: "00", bcast_key_hex: bcast_hex)
      }.to raise_error(ArgumentError, /lorenz_seed_hex/)
    end

    it "Tree with 64-hex AES (wrong size for LoRa) raises in #commands" do
      builder = described_class.new(session: session, device: tree, aes_key_hex: aes_coap_hex, lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex, bcast_key_hex: bcast_hex)
      expect { builder.commands }.to raise_error(ArgumentError, /AES-128/)
    end

    it "Gateway with 32-hex AES raises in #commands" do
      builder = described_class.new(session: session, device: gateway, aes_key_hex: aes_lora_hex, bcast_key_hex: bcast_hex)
      expect { builder.commands }.to raise_error(ArgumentError, /AES-256/)
    end

    it "rejects non-hex lorenz_seed_hex (64 chars but with Z's)" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: "Z" * 64, bcast_key_hex: bcast_hex)
      }.to raise_error(ArgumentError, /lorenz_seed_hex must be hexadecimal/)
    end

    it "rejects non-hex ota_seal_pub_hex (64 chars but with Z's)" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex,
                            lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: "Z" * 64, bcast_key_hex: bcast_hex)
      }.to raise_error(ArgumentError, /ota_seal_pub_hex must be hexadecimal/)
    end

    it "rejects non-hex bcast_key_hex (32 chars but with Z's) — FW.2 (в)" do
      expect {
        described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex,
                            lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex, bcast_key_hex: "Z" * 32)
      }.to raise_error(ArgumentError, /bcast_key_hex must be hexadecimal/)
    end

    it "requires bcast_key_hex on Gilka B too — KEYB lives in MCU Flash on both branches" do
      gilka_b = build(:provisioning_session, :gilka_b)
      expect {
        described_class.new(session: gilka_b, device: tree, aes_key_hex: aes_lora_hex,
                            lorenz_seed_hex: k_seed_hex, ota_seal_pub_hex: seal_pub_hex)
      }.to raise_error(ArgumentError, /bcast_key_hex is required/)
    end

    it "raises on unknown gilka value at #commands" do
      session.gilka = "C"
      builder = described_class.new(session: session, device: tree, aes_key_hex: aes_lora_hex, lorenz_seed_hex: k_seed_hex,
                                    ota_seal_pub_hex: seal_pub_hex, bcast_key_hex: bcast_hex)
      expect { builder.commands }.to raise_error(ArgumentError, /Unknown gilka/)
    end
  end
end
