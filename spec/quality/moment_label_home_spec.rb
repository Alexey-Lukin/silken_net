# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.37] Годину на екрані друкує ОДИН дім — `ApplicationComponent#moment_label`: разом із
# датою і зоною ділянки. Голий `strftime` друкує UTC застосунку мовчки, і так робила решта
# екранів, коли правило застосували лише до моменту візиту: підпис засвідчувача виглядав
# раніше за сам візит.
#
# ⚠️ Стеля: гейт бачить ЛІТЕРАЛ із годиною. Формат, винесений у константу (поле
# `datetime-local` форми запису), і дату без часу він не судить — обидва законні.
RSpec.describe "[SEC.37] Годину на екрані друкує один дім" do # rubocop:disable RSpec/DescribeClass
  it "решта компонентів години не форматують" do
    printing_hours = Dir[Rails.root.join("app/views/**/*.rb")].select do |path|
      File.readlines(path).any? { |line| !line.lstrip.start_with?("#") && line.match?(/%[-0^#]*[HIklTRXc]/) }
    end

    # `eq`, не `be_empty`: дім у списку доводить, що скан узагалі щось бачить.
    expect(printing_hours.map { |path| path.delete_prefix("#{Rails.root}/") })
      .to eq([ "app/views/components/application_component.rb" ])
  end
end
