# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe FactoryFlashing::UidReadout do
  describe ".words" do
    it "парсить канонічний рядок CLI (адреса : три слова)" do
      stdout = <<~OUT
        Reading 32-bit memory content
          Size          : 12 Bytes
          Address:      : 0x1fff7590

        0x1FFF7590 : 0039002F 31385115 38323634
      OUT

      expect(described_class.words(stdout)).to eq([ 0x0039002F, 0x31385115, 0x38323634 ])
    end

    it "толерантний до 0x-префіксів і нижнього регістру слів" do
      expect(described_class.words("0x1fff7590: 0x0039002f 0x31385115 0x38323634"))
        .to eq([ 0x0039002F, 0x31385115, 0x38323634 ])
    end

    it "не губить першого слова за кольоровими кодами CLI, що стоять упритул до тексту" do
      painted = "\e[39;49m\e[0m0x1FFF7590 : \e[39;49m0039002F \e[39;49m31385115 \e[39;49m38323634\e[0m\n"

      expect(described_class.words(painted)).to eq([ 0x0039002F, 0x31385115, 0x38323634 ])
    end

    it "nil без адресного рядка (чужий/порожній вивід — Session відмовляє записом)" do
      expect(described_class.words("FAKE-CLI OK")).to be_nil
      expect(described_class.words(nil)).to be_nil
    end

    it "nil при <3 словах після адреси (обрізаний вивід)" do
      expect(described_class.words("0x1FFF7590 : 0039002F 31385115")).to be_nil
    end
  end

  # У повідомлення про відмову йде лише рядок UID: решта виводу — це Flash плати на джизі.
  describe ".line" do
    it "віддає рядок з даними UID, а не шапку читання й не сусідню сторінку ключів" do
      stdout = "  Address:      : 0x1fff7590\n\e[39;49m0x1FFF7590 : 0039002F 31385115\n0x0803E000 : 4B45594C\n"

      expect(described_class.line(stdout)).to eq("0x1FFF7590 : 0039002F 31385115")
      expect(described_class.line("0x0803E000 : 4B45594C")).to be_nil
    end
  end

  describe ".key_page_word" do
    it "читає перше слово сторінки ключів і крізь кольорові коди CLI" do
      expect(described_class.key_page_word("0x0803E000 : FFFFFFFF")).to eq(0xFFFFFFFF)
      expect(described_class.key_page_word("\e[39;49m0x0803E000 : \e[39;49m4B45594C\e[0m")).to eq(0x4B45594C)
      expect(described_class.key_page_word("Error: No debug probe detected.")).to be_nil
    end
  end

  # Читаємо рівно ті байти, що просить preflight, і рівно ті слова, що пише конвеєр: розійдеться запис, адреса чи
  # довжина — своя Королева стане безіменною, а чужу пустять за оголошенням.
  describe ".queen_uid" do
    let(:queen) { create(:gateway, uid: "SNET-Q-0000000A") }
    let(:page) do
      written = FactoryFlashing::CommandBuilder.new(session: build(:provisioning_session, gilka: "A"), device: queen,
                                                    aes_key_hex: "F" * 64, bcast_key_hex: "B" * 32)
      addr, size = written.commands.first[/-r32 (0x0803F800 \d+)/, 1].split.map { |arg| Integer(arg) }
      flash_dump(flash_image(written.commands), addr, size)
    end

    it "віддає ім'я, яке записав конвеєр, — і крізь коди кольору, і поруч із сусідніми читаннями" do
      expect(page.lines.size).to be > 1 # ім'я не вміщається в один рядок CLI
      expect(described_class.queen_uid(page)).to eq("SNET-Q-0000000A")

      painted = "0x1FFF7590 : 0039002F 31385115 38323634\n0x0803E000 : 4B45594C\n  Address:      : 0x0803F800\n" \
                "#{page.gsub(/(?<= )\h{8}/) { |word| "\e[39;49m#{word}" }}\n"
      expect(described_class.queen_uid(painted)).to eq("SNET-Q-0000000A")
    end

    it "nil, де імені нашої форми немає: стерта, обірвана, з чужою магією, з довжиною поза ім'ям" do
      [ "0x0803F800 : FFFFFFFF FFFFFFFF FFFFFFFF FFFFFFFF\n0x0803F810 : FFFFFFFF",
        "0x0803F800 : 51554944",
        page.sub("51554944", "4B45594C"),
        page.sub("454E530F", "454E530E"),
        "0x0803E000 : 4B45594C", nil ].each { |stdout| expect(described_class.queen_uid(stdout)).to be_nil, stdout.inspect }
    end
  end

  describe ".uid_hex" do
    it "склеює слова у канонічний 24-hex паспорт (форма trees.silicon_uid_hex)" do
      expect(described_class.uid_hex([ 0x0039002F, 0x31385115, 0x38323634 ]))
        .to eq("0039002F3138511538323634")
    end
  end
end
