# frozen_string_literal: true

require_relative 'test_helper'

begin
  require_relative './lib/helper'
rescue LoadError
end

class JSONInRactorTest < Test::Unit::TestCase
  unless Ractor.method_defined?(:value)
    module RactorBackport
      refine Ractor do
        alias_method :value, :take
      end
    end

    using RactorBackport
  end

  def test_generate
    roundtrip_test(:generate, :parse)
  end

  def test_dump
    roundtrip_test(:dump, :load)
  end

  def roundtrip_test(generator_method, parser_method)
    pid = fork do
      Warning[:experimental] = false
      generator = Ractor.new(generator_method) do |generator_method|
        json = JSON.public_send(generator_method, {
          'a' => 2,
          'b' => 3.141,
          'c' => 'c',
          'd' => [ 1, "b", 3.14 ],
          'e' => { 'foo' => 'bar' },
          'g' => "\"\0\037",
          'h' => 1000.0,
          'i' => 0.001
        })
        JSON.parse(json)
      end

      parser = Ractor.new(parser_method) do |parser_method|
        JSON.public_send(parser_method, '{"a":2,"b":3.141,"c":"c","d":[1,"b",3.14],"e":{"foo":"bar"},' +
                      '"g":"\\"\\u0000\\u001f","h":1000.0,"i":0.001}')
      end

      actual_json = generator.value
      expected_json = parser.value
      if expected_json == actual_json
        exit 0
      else
        puts "Expected:"
        puts expected_json
        puts "Actual:"
        puts actual_json
        puts
        exit 1
      end
    end
    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end

  def test_coder
    coder = JSON::Coder.new.freeze
    assert Ractor.shareable?(coder)
    pid = fork do
      Warning[:experimental] = false
      r = Ractor.new(coder) do |coder|
        json = coder.dump({
          'a' => 2,
          'b' => 3.141,
          'c' => 'c',
          'd' => [ 1, "b", 3.14 ],
          'e' => { 'foo' => 'bar' },
          'g' => "\"\0\037",
          'h' => 1000.0,
          'i' => 0.001
        })
        coder.load(json)
      end
      expected_json = JSON.parse('{"a":2,"b":3.141,"c":"c","d":[1,"b",3.14],"e":{"foo":"bar"},' +
                      '"g":"\\"\\u0000\\u001f","h":1000.0,"i":0.001}')
      actual_json = r.value

      if expected_json == actual_json
        exit 0
      else
        puts "Expected:"
        puts expected_json
        puts "Actual:"
        puts actual_json
        puts
        exit 1
      end
    end
    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end

  def test_parse_object_names_in_parallel
    pid = fork do
      Warning[:experimental] = false
      ractors = 4.times.map do |id|
        Ractor.new(id) do |id|
          names = Array.new(50) { |i| "ractor_#{id}_name_#{i}" }
          json = JSON.generate(names.map { |name| { name => id, "shared_name" => id } })
          mismatch = nil
          100.times do
            JSON.parse(json).zip(names) do |object, name|
              next if object == { name => id, "shared_name" => id }
              mismatch ||= [{ name => id, "shared_name" => id }, object]
            end
          end
          mismatch
        end
      end
      mismatches = ractors.map(&:value).compact
      if mismatches.empty?
        exit 0
      else
        mismatches.each do |expected, actual|
          puts "Expected:", expected.inspect, "Actual:", actual.inspect
        end
        exit 1
      end
    end
    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end

  def test_object_names_kept_per_ractor
    omit "no object name table kept across parses" unless ractor_name_cache_expected?

    pid = fork do
      Warning[:experimental] = false
      # Parses on a thread that then ends, so that no stale reference to a name stays on a stack the GC scans.
      # Each name is in two objects in a row, so that the table keeps it.
      Thread.new { JSON.parse("[" + Array.new(100) { |i| %({"main_name_#{i}": 1},{"main_name_#{i}": 1}) }.join(",") + "]"); nil }.join
      ractor = Ractor.new do
        JSON.parse("[" + Array.new(5000) { |i| %({"other_name_#{i}": 1},{"other_name_#{i}": 1}) }.join(",") + "]")
        nil
      end
      ractor.value
      3.times { GC.start }
      live = ObjectSpace.each_object(String).to_a.count { |string| string.b.match?(/\Amain_name_\d+\z/) }
      puts "#{live} of 100 names survived: another Ractor's names replaced this Ractor's" unless live == 100
      exit(live == 100)
    end
    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end

  def test_resumable_parser_continued_in_another_ractor
    omit "no object name table kept across parses" unless ractor_name_cache_expected?

    # No string literal here equals "late_name", and keys holds copies, so after the parser finishes in the forked
    # process's main Ractor, only that Ractor's name table can keep the interned "late_name" alive. "late_name" is in
    # two objects in a row, so that the table keeps it.
    pid = fork do
      Warning[:experimental] = false
      ractor = Ractor.new do
        parser = JSON::ResumableParser.new
        parser << '[{"resumed_name": 1}, {"resumed'
        parser.parse
        parser
      end
      parser = ractor.value
      ractor = nil
      4.times { GC.start }
      keys = nil
      # Parses on a thread that then ends, so that no stale reference to a name stays on a stack the GC scans.
      Thread.new do
        parser << '_name": 2}, {"late_name": 3}, {"late_name": 4}]'
        parser.parse
        keys = parser.value.map { |object| object.keys.first.dup }
        parser.clear
        nil
      end.join
      3.times { GC.start }
      live = ObjectSpace.each_object(String).to_a.count { |string| string.frozen? && string.b.match?(/\Alate_name\z/) }
      ok = keys[0, 2] == ["resumed_name", "resumed_name"] && keys[2, 2].all?(/\Alate_name\z/) && live == 1
      puts "Keys: #{keys.inspect}; live late_name: #{live} (the name isn't kept by this Ractor's table)" unless ok
      exit(ok)
    end
    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end if defined?(JSON::ResumableParser)


  class NonNative
    def initialize(value)
      @value = value
    end
  end

  def test_coder_proc
    block = Ractor.shareable_proc { |value| value.as_json }
    coder = JSON::Coder.new(&block).freeze
    assert Ractor.shareable?(coder)

    pid = fork do
      Warning[:experimental] = false
      assert_equal [{}], Ractor.new(coder) { |coder|
        coder.load('[{}]')
      }.value
    end

    _, status = Process.waitpid2(pid)
    assert_predicate status, :success?
  end if Ractor.respond_to?(:shareable_proc)

  private

  def ractor_name_cache_expected?
    RUBY_ENGINE == "ruby" && Gem::Version.new(RUBY_VERSION) >= Gem::Version.new("3.0.1")
  end
end if defined?(Ractor) && Process.respond_to?(:fork)
