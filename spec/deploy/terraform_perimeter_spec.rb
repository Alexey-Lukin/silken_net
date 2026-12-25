# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "spec_helper"
require_relative "../support/repo_root"

# Two doors into the live project, both closed on 2026-12-25 (docs/06_01 §Firewall, 06_04 §1.1), and
# nothing else reads them: `terraform validate` is happy with any string, and Ops · TF Drift compares
# the code with the cloud — loosen the code, apply it, and the detector is green.
# Ceiling: the ref pattern is judged as text by Ruby, not by the CEL engine of Google; that the live
# provider refuses an old tag was shown by a run of the tag's own terraform_drift.yml.
RSpec.describe "terraform perimeter — who may enter" do # rubocop:disable RSpec/DescribeClass
  # Code only: the likeliest slip of an incident day is the right line commented out above the open one.
  def code(file) = REPO_ROOT.join("terraform", file).read.lines.reject { it.lstrip.start_with?("#", "//") }.join

  let(:condition) { code("wif.tf")[/^\s*attribute_condition\s*=\s*"(.*)"$/, 1] }
  let(:firewall) { code("vpc.tf").scan(/^resource "google_compute_firewall" "(\w+)" \{(.*?)^\}/m).to_h }

  it "gives a deploy token to this owner's main and releases from v0.12.0 on, and to no other ref" do
    # The whole condition, not its parts: one `|| …` at the end would outrank every `&&` before it.
    shape = %r{\Aassertion\.repository_owner\.lowerAscii\(\) == '\$\{lower\(split\("/", var\.github_repository\)\[0\]\)\}' && \(assertion\.ref == 'refs/heads/main' \|\| assertion\.ref\.matches\('([^']+)'\)\)\z}
    expect(condition).to match(shape)

    tags = Regexp.new(condition[shape, 1])
    allowed = %w[v0.12.0 v0.19.3 v0.20.0 v0.100.1 v1.0.0 v10.2.33].map { "refs/tags/#{it}" }
    refused = %w[v0.1.0 v0.6.0 v0.9.0 v0.11.0 v0.12.0-rc1 v0.12 v00.12.0 x-v0.12.0].map { "refs/tags/#{it}" } +
              %w[refs/heads/v0.12.0 refs/heads/main2 refs/pull/1/merge]
    expect(allowed.grep_v(tags)).to be_empty
    expect(refused.grep(tags)).to be_empty
  end

  it "binds that token to this repository alone" do
    members = code("wif.tf").scan(/^\s*member\s*=\s*"(principal[^"]*)"/).flatten
    expect(members).to contain_exactly(end_with("/attribute.repository/${lower(var.github_repository)}"))
  end

  it "lets the web in only from Cloudflare; the world reaches nothing but the CoAP port" do
    expect(firewall.fetch("allow_web")[/^\s*source_ranges\s*=\s*(.+)$/, 1]).to eq("local.cloudflare_ipv4")

    world = firewall.select { |_, body| body.include?("0.0.0.0/0") }
    expect(world.keys).to contain_exactly("allow_coap", "deny_all_ingress")
    expect(world["allow_coap"].scan(/protocol\s*=\s*"(\w+)"/).flatten).to eq(%w[udp])

    ranges = code("vpc.tf")[/^\s*cloudflare_ipv4\s*=\s*\[(.*?)\]/m, 1].scan(/"([^"]+)"/).flatten
    expect(ranges).to all(match(%r{\A\d+\.\d+\.\d+\.\d+/(1[2-9]|2\d)\z}))
    expect(ranges.size).to be >= 10
  end
end
