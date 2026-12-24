# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.37] Годину людині друкує ОДИН дім — `SilkenNet::MomentLabel` (у компонентах
# `moment_label`): разом із датою і зоною ділянки. Голий `strftime` друкує UTC застосунку
# мовчки, і так робила решта екранів, коли правило застосували лише до моменту візиту: підпис
# засвідчувача виглядав раніше за сам візит. `l(` і `to_fs` — ті самі двері: формат живе в
# локалі, а зона — однаково UTC.
#
# ⚠️ Стелі, названі поіменно — цього гейт НЕ бачить:
#   · формат у константі (поле `datetime-local` форми запису, `MaintenanceRecord::SITE_TIME_INPUT_FORMAT`);
#   · рядок ISO, який вивели як є: так жили системна панель і проза тривоги — носії там
#     `system_health/show_spec` і приклад про `*_at` в `ews_alert_spec`;
#   · правильність ЗОНИ, поданої в дім: забутий `zone:` друкує названий UTC — її тримають
#     приклади самих екранів;
#   · JavaScript.
RSpec.describe "[SEC.37] Годину людині друкує один дім" do # rubocop:disable RSpec/DescribeClass
  # Директива з годиною в `strftime` · `l(`/`localize(` · `to_fs`/`to_formatted_s`.
  let(:printing) { /%[-0^#]*[HIklTRXc]|(?<!\w)l(?:ocalize)?\(|\.to_(?:fs|formatted_s)\b/ }

  def printers(pattern)
    paths = Dir[Rails.root.join(pattern)].select do |path|
      File.readlines(path).any? { |line| !line.lstrip.start_with?("#") && line.match?(printing) }
    end
    paths.map { |path| path.delete_prefix("#{Rails.root}/") }
  end

  it "жоден екран і жоден лист години не форматує сам" do
    expect(printers("app/views/**/*.{rb,erb}")).to be_empty
  end

  # Ліхтар: порожній перелік вище доводить щось лише тоді, коли той самий скан бачить дім.
  it "скан бачить те, що забороняє" do
    expect(printers("lib/silken_net/moment_label.rb")).to eq([ "lib/silken_net/moment_label.rb" ])

    forbidden = [ "l(record.created_at, format: :short)", "helpers.localize(at)", "at.to_fs(:short)", 'at.strftime("%-H")' ]
    lawful = [ "url(x)", "html(x)", "render_label(f)", 'at.strftime("%d.%m.%Y")' ]
    expect((forbidden + lawful).grep(printing)).to eq(forbidden)
  end
end
