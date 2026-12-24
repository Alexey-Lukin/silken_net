# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "open3"

# [SEC.3] Factory Flashing — subprocess executor with dry-run default.
#
# In `dry_run: true` mode (default for this iteration) Executor only prints
# each command to the configured IO. Real subprocess spawning requires
# `dry_run: false` plus a STM32_Programmer_CLI binary in PATH; otherwise it
# raises immediately rather than silently skipping writes.
#
# Both modes print every command (redacted) BEFORE it runs: a live run takes a
# minute, and a silent one gets interrupted or launched a second time.
#
# Captured per-command stdout/stderr/exit-status is exposed via #results so
# callers (Session) can persist a transcript in AuditLog metadata.
module FactoryFlashing
  class Executor
    Result = Struct.new(:command, :stdout, :stderr, :status, keyword_init: true)

    # Статус команди, яку запустили, а коду виходу немає: її перервав сигнал або вона ще біжить.
    # Не nil — nil означає dry-run (AuditTrail).
    LAUNCHED = -1

    class ProgrammerMissingError < StandardError; end
    class CommandFailedError < StandardError; end

    attr_reader :results

    def initialize(dry_run: true, io: $stdout, programmer_path: nil)
      @dry_run = dry_run
      @io = io
      @programmer_path = programmer_path
      @results = []
    end

    def dry_run?
      @dry_run
    end

    # @param commands [Array<String>]
    def run(commands)
      ensure_programmer_available! unless dry_run?
      commands.each { |cmd| execute_single(cmd) }
      results
    end

    private

    def execute_single(command)
      @io.puts("[#{dry_run? ? 'dry-run' : 'live'}] #{self.class.redact(command)}")
      if dry_run?
        @results << Result.new(command: command, stdout: "", stderr: "", status: nil)
        return
      end

      # У транскрипт — ДО запуску: команда, яку обірвав сигнал, плати теж торкалась, і саме за цим
      # рядком Session впізнає, що KEYL міг лягти на чип.
      result = Result.new(command: command, stdout: "", stderr: "", status: LAUNCHED)
      @results << result
      # Сигнал приймаємо лише тут, поки чекаємо на CLI: решту живого прогону Session тримає під `:never`.
      result.stdout, result.stderr, status =
        Thread.handle_interrupt(SignalException => :immediate) { Open3.capture3(command) }
      result.status = status.exitstatus || LAUNCHED
      return if status.success?

      raise CommandFailedError, "exit=#{status.exitstatus} cmd=#{self.class.redact(command)} — #{self.class.reason(result)}"
    end

    # Дані `-w32` — це ключі, виведені зі справжнього master key. Друк обох режимів і
    # повідомлення помилки (Session персистить його в `provisioning_sessions.
    # error_message`) несуть лише адресу й кількість слів — позиційно, до наступної
    # опції, тож формат слова (`0x`/`0X`/без префікса) редакції не обходить. У
    # словах CLI про помилку дані можуть відлунювати (verify, помилка аргументу) — там маскується
    # кожне число з `0x`, хоч би й один байт («byte = 0x4C instead of 0x53»), кожне
    # 8-hex-слово без префікса і рядок байтів («4C 53»); адреси теж — адресу несе редагована команда.
    HEX_DATA = /0[xX]\h+|\h{8}|\b\h{2}(?:\s+\h{2})+\b/

    # Причина — словами самого CLI. Він пише помилки у STDOUT, а stderr лишає порожнім (2.24.0), і доти провал не казав
    # нічого, крім коду виходу. Зі stdout — лише рядки «Error»: решта виводу — вміст Flash.
    def self.reason(result)
      errors = result.stdout.gsub(UidReadout::ANSI, "").lines.grep(/error/i)
      [ *errors, *result.stderr.lines ].map(&:strip).reject(&:empty?).join(" · ").gsub(HEX_DATA, "<hex>").presence ||
        "причини CLI не назвав"
    end

    def self.redact(command)
      command.gsub(/(-w32\s+\S+)((?:\s+(?!-)\S+)+)/) { "#{$1} <#{$2.split.size} words>" }
    end

    def ensure_programmer_available!
      bin = @programmer_path || CommandBuilder::PROGRAMMER
      return if self.class.programmer_available?(bin)

      raise ProgrammerMissingError,
            "#{bin} not found in PATH — install STM32CubeProgrammer CLI or run with dry_run: true"
    end

    # Class-level probe so specs can stub it without violating RSpec/SubjectStub
    # (stubbing the subject under test). Returns true if the binary is in PATH.
    # Pure-Ruby lookup avoids shelling out (no command injection surface).
    def self.programmer_available?(bin)
      return false if bin.nil? || bin.empty?

      if bin.include?(File::SEPARATOR) || (File::ALT_SEPARATOR && bin.include?(File::ALT_SEPARATOR))
        return File.file?(bin) && File.executable?(bin)
      end

      exts = ENV["PATHEXT"] ? ENV["PATHEXT"].split(File::PATH_SEPARATOR) : [ "" ]
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |dir|
        exts.any? do |ext|
          candidate = File.join(dir, "#{bin}#{ext}")
          File.file?(candidate) && File.executable?(candidate)
        end
      end
    end
  end
end
