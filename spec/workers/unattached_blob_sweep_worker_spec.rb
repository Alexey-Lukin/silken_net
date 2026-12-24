# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe UnattachedBlobSweepWorker, type: :worker do
  before { allow(EcosystemHealingWorker).to receive(:perform_async) }

  def blob(age:)
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new("frame"), filename: "frame.jpg", content_type: "image/jpeg")
                       .tap { |blob| blob.update_columns(created_at: age.ago) }
  end

  it "destroys a file nobody holds, and gives a fresh one a day" do
    orphan = blob(age: 2.days)
    blob(age: 1.hour)

    expect { described_class.new.perform }.to have_enqueued_job(ActiveStorage::PurgeJob).exactly(:once).with(orphan)
  end

  # Мініатюра — теж файл із власним рядком: її тримає не запис, а варіант кадру.
  it "leaves the evidence and its thumbnail alone" do
    image = Vips::Image.black(8, 8, bands: 3).copy(interpretation: :srgb).pngsave_buffer
    record = create(:maintenance_record, photos: [ { io: StringIO.new(image), filename: "a.png", content_type: "image/png" } ])
    record.photos.first.variant(:thumb).processed
    ActiveStorage::Blob.update_all(created_at: 2.days.ago)

    expect(ActiveStorage::Blob.count).to eq(2)
    expect { described_class.new.perform }.not_to have_enqueued_job(ActiveStorage::PurgeJob)
  end
end
