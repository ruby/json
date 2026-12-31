# frozen_string_literal: true
module JSON
  module TruffleRuby
    module Generator
      MAP = {
        "\x0" => '\u0000',
        "\x1" => '\u0001',
        "\x2" => '\u0002',
        "\x3" => '\u0003',
        "\x4" => '\u0004',
        "\x5" => '\u0005',
        "\x6" => '\u0006',
        "\x7" => '\u0007',
        "\b"  =>  '\b',
        "\t"  =>  '\t',
        "\n"  =>  '\n',
        "\xb" => '\u000b',
        "\f"  =>  '\f',
        "\r"  =>  '\r',
        "\xe" => '\u000e',
        "\xf" => '\u000f',
        "\x10" => '\u0010',
        "\x11" => '\u0011',
        "\x12" => '\u0012',
        "\x13" => '\u0013',
        "\x14" => '\u0014',
        "\x15" => '\u0015',
        "\x16" => '\u0016',
        "\x17" => '\u0017',
        "\x18" => '\u0018',
        "\x19" => '\u0019',
        "\x1a" => '\u001a',
        "\x1b" => '\u001b',
        "\x1c" => '\u001c',
        "\x1d" => '\u001d',
        "\x1e" => '\u001e',
        "\x1f" => '\u001f',
        '"'   =>  '\"',
        '\\'  =>  '\\\\',
        '<' => '\\u003c',
      }.freeze # :nodoc:

      ESCAPE_PATTERN = /["\\\x0-\x1f]/

      SCRIPT_SAFE_ESCAPE_PATTERN = Regexp.union(ESCAPE_PATTERN, /<(?=\/?script)/i, /<(?=!--)/)

      def self.native_type?(value) # :nodoc:
        (false == value || true == value || nil == value || String === value || Symbol === value || Array === value || Hash === value || Integer === value || Float === value || Fragment === value)
      end

      def self.strict_object_to_json(value, state) # :nodoc:
        if (as_json = state.as_json)
          value = as_json.call(value, false)
          return value.to_json(state) if native_type?(value)
          raise GeneratorError.new("#{value.class} returned by #{as_json} not allowed in JSON", value)
        end
        raise GeneratorError.new("#{value.class} not allowed in JSON", value)
      end

      def self.string_to_json(original, state, args, as_json_allowed) # :nodoc:
        string = original

        if as_json_allowed && state.strict? && state.as_json
          unless valid_encoding?(string)
            coerced = state.as_json.call(string, false)
            unless coerced.equal?(string)
              # as_json is only called once, so a new string that is still
              # invalid raises instead of calling it again.
              coerced = coerced.name if coerced.is_a?(::Symbol)
              unless coerced.is_a?(::String)
                if state.strict? && !native_type?(coerced)
                  raise GeneratorError.new("#{coerced.class} returned by #{state.as_json} not allowed in JSON", coerced)
                elsif coerced.respond_to?(:to_json)
                  return coerced.to_json(state, *args)
                else
                  return string_to_json(String(coerced.to_s), state, args, false)
                end
              end
              unless valid_encoding?(coerced)
                raise GeneratorError.new("source sequence is illegal/malformed utf-8", original)
              end
              string = coerced
            end
          end
        end

        if string.encoding == ::Encoding::UTF_8
          unless string.valid_encoding?
            raise GeneratorError.new("source sequence is illegal/malformed utf-8", original)
          end
        else
          string = string.encode(::Encoding::UTF_8)
        end

        if state.ascii_only?
          %("#{utf8_to_json_ascii(string, state.script_safe)}")
        else
          %("#{utf8_to_json(string, state.script_safe)}")
        end
      rescue Encoding::UndefinedConversionError => error
        raise ::JSON::GeneratorError.new(error.message, original)
      end

      def self.native_key?(key) # :nodoc:
        (Symbol === key || String === key)
      end

      def self.valid_encoding?(string) # :nodoc:
        return true if ::String === string && string.ascii_only?
        return false unless string.encoding == ::Encoding::UTF_8 || string.encoding == ::Encoding::US_ASCII
        string.is_a?(Symbol) || string.valid_encoding?
      end

      # Convert a UTF8 encoded Ruby string _string_ to a JSON string, encoded with
      # UTF16 big endian characters as \u????, and return it.
      def self.utf8_to_json(string, script_safe = false) # :nodoc:
        pattern = script_safe ? SCRIPT_SAFE_ESCAPE_PATTERN : ESCAPE_PATTERN
        if pattern.match?(string)
          string.gsub(pattern, MAP)
        else
          string
        end
      end

      def self.utf8_to_json_ascii(original_string, script_safe = false) # :nodoc:
        string = utf8_to_json(original_string, script_safe).b
        string.gsub!(/(
          (?:
           [\xc2-\xdf][\x80-\xbf]    |
           [\xe0-\xef][\x80-\xbf]{2} |
           [\xf0-\xf4][\x80-\xbf]{3}
          )+ |
          [\x80-\xc1\xf5-\xff]       # invalid
        )/nx) { |c|
          c.size == 1 and raise GeneratorError.new("invalid utf8 byte: '#{c}'", original_string)
          s = c.encode(::Encoding::UTF_16BE, ::Encoding::UTF_8).unpack('H*')[0]
          s.force_encoding(::Encoding::BINARY)
          s.gsub!(/.{4}/n, '\\\\u\&')
          s.force_encoding(::Encoding::UTF_8)
        }
        string.force_encoding(::Encoding::UTF_8)
        string
      rescue => e
        raise GeneratorError.new(e.message, original_string)
      end

      def self.valid_utf8?(string)
        encoding = string.encoding
        (encoding == Encoding::UTF_8 || encoding == Encoding::ASCII) &&
          string.valid_encoding?
      end

      # This class is used to create State instances, that are use to hold data
      # while generating a JSON text from a Ruby data structure.
      class State
        singleton_class.attr_accessor :default_sort_keys_proc # :nodoc:
        singleton_class.attr_accessor :rfc8785_number_formatter_proc # :nodoc:
        singleton_class.attr_accessor :rfc8785_sort_keys_proc # :nodoc:

        def self.generate(obj, opts = nil, io = nil)
          new(opts).generate(obj, io)
        end

        # Creates a State object from _opts_, which ought to be Hash to create
        # a new State instance configured by _opts_, something else to create
        # an unconfigured instance. If _opts_ is a State object, it is just
        # returned.
        def self.from_state(opts)
          if opts
            case
            when self === opts
              return opts.validate_rfc8785
            when opts.respond_to?(:to_hash)
              return new(opts.to_hash)
            when opts.respond_to?(:to_h)
              return new(opts.to_h)
            end
          end
          new
        end

        # Instantiates a new State object, configured by _opts_.
        #
        # _opts_ can have the following keys:
        #
        # * *indent*: a string used to indent levels (default: ''),
        # * *space*: a string that is put after, a : or , delimiter (default: ''),
        # * *space_before*: a string that is put before a : pair delimiter (default: ''),
        # * *object_nl*: a string that is put at the end of a JSON object (default: ''),
        # * *array_nl*: a string that is put at the end of a JSON array (default: ''),
        # * *script_safe*: true if script tags and HTML comments should be escaped
        #   as to make the JSON object safe to interpolate in a script tag (default: false).
        # * *check_circular*: is deprecated now, use the :max_nesting option instead,
        # * *max_nesting*: sets the maximum level of data structure nesting in
        #   the generated JSON, max_nesting = 0 if no maximum should be checked.
        # * *allow_nan*: true if NaN, Infinity, and -Infinity should be
        #   generated, otherwise an exception is thrown, if these values are
        #   encountered. This options defaults to false.
        def initialize(opts = nil)
          @indent                = ''
          @space                 = ''
          @space_before          = ''
          @object_nl             = ''
          @array_nl              = ''
          @allow_nan             = false
          @ascii_only            = false
          @as_json               = false
          @depth                 = 0
          @buffer_initial_length = 1024
          @script_safe           = false
          @strict                = false
          @max_nesting           = 100
          @sort_keys             = false
          @allow_duplicate_key   = false
          @rfc8785               = false
          _configure(**opts) if opts
        end

        # This string is used to indent levels in the JSON text.
        attr_reader :indent

        def indent=(value)
          @indent = string_config(:indent, value)
        end

        # This string is used to insert a space between the tokens in a JSON
        # string.
        attr_reader :space

        def space=(value)
          @space = string_config(:space, value)
        end

        # This string is used to insert a space before the ':' in JSON objects.
        attr_reader :space_before

        def space_before=(value)
          @space_before = string_config(:space_before, value)
        end

        # This string is put at the end of a line that holds a JSON object (or
        # Hash).
        attr_reader :object_nl

        def object_nl=(value)
          @object_nl = string_config(:object_nl, value)
        end

        # This string is put at the end of a line that holds a JSON array.
        attr_reader :array_nl

        def array_nl=(value)
          @array_nl = string_config(:array_nl, value)
        end

        # This proc converts unsupported types into native JSON types.
        attr_reader :as_json

        def as_json=(value)
          raise FrozenError, "can't modify frozen #{self.class}: #{inspect}" if frozen?
          value = value.to_proc if !(Proc === value) && value.respond_to?(:to_proc)
          unless Proc === value
            raise TypeError, "as_json must be a Proc"
          end
          @as_json = value
        end

        # This integer returns the maximum level of data structure nesting in
        # the generated JSON, max_nesting = 0 if no maximum is checked.
        attr_reader :max_nesting

        def max_nesting=(max_nesting)
          @max_nesting = max_nesting ? nesting_config("max_nesting", max_nesting) : 0
        end

        # If this attribute is set to true, script tags and HTML comments will be escaped in
        # all json strings.
        attr_accessor :script_safe

        # If this attribute is set to true, attempting to serialize types not
        # supported by the JSON spec will raise a JSON::GeneratorError
        attr_accessor :strict

        # Controls key sorting in the generated JSON. If set to +true+, object
        # keys are sorted by key lexicographically. If set to a Proc, it
        # receives the entire Hash and must return a Hash with its pairs in the
        # desired order.
        attr_reader :sort_keys

        # Controls whether RFC8785 (canonicalization) mode is enabled. Otherwise returns false.
        attr_writer :rfc8785

        def sort_keys=(value) # :nodoc:
          type_error = false
          @sort_keys = case value
          when Proc
            value
          when true
            State.default_sort_keys_proc
          when nil, false
            false
          else
            type_error = true
            false
          end

          if type_error
            raise TypeError, "The `sort_keys` argument must be a boolean or a Proc"
          end

          @sort_keys
        end

        # :stopdoc:
        attr_reader :buffer_initial_length

        def buffer_initial_length=(length)
          if length > 0
            @buffer_initial_length = length
          end
        end
        # :startdoc:

        # This integer returns the current depth data structure nesting in the
        # generated JSON.
        attr_reader :depth

        def depth=(depth)
          @depth = depth ? nesting_config("depth", depth) : 0
        end

        private def string_config(name, value)
          return '' unless value
          raise TypeError, "#{name} must be a String" unless String === value
          value
        end

        private def integer_config(value)
          Integer.try_convert(value) or raise TypeError, "no implicit conversion of #{value.class} into Integer"
        end

        # Mirrors NUM2INT in the C extension.
        private def nesting_config(name, value)
          value = integer_config(value)
          if value > 2**31 - 1
            raise RangeError, "integer #{value} too big to convert to 'int'"
          elsif value < -(2**31)
            raise RangeError, "integer #{value} too small to convert to 'int'"
          elsif value.negative?
            raise ArgumentError, "#{name} must be >= 0 (got #{value})"
          end
          value
        end

        def check_max_nesting # :nodoc:
          return if @max_nesting.zero?
          current_nesting = depth + 1
          current_nesting > @max_nesting and
            raise NestingError, "nesting of #{current_nesting} is too deep. Did you try to serialize objects with circular references?"
        end

        # Returns true, if circular data structures are checked,
        # otherwise returns false.
        def check_circular?
          !@max_nesting.zero?
        end

        # Returns true if NaN, Infinity, and -Infinity should be considered as
        # valid JSON and output.
        def allow_nan?
          @allow_nan
        end

        # Returns true, if only ASCII characters should be generated. Otherwise
        # returns false.
        def ascii_only?
          @ascii_only
        end

        # Returns true, if script tags and HTML comments are escaped. Otherwise returns false.
        def script_safe?
          @script_safe
        end

        # Returns true, if strict mode is enabled. Otherwise returns false.
        # Strict mode only allow serializing JSON native types: Hash, Array,
        # String, Integer, Float, true, false and nil.
        def strict?
          @strict
        end

        # Returns true, if RFC8785 (canonicalization) mode is enabled. Otherwise returns false.
        def rfc8785?
          @rfc8785
        end

        def validate_rfc8785 # :nodoc:
          if @rfc8785
            option = if !@indent.empty? then :indent
                     elsif !@space.empty? then :space
                     elsif !@space_before.empty? then :space_before
                     elsif !@object_nl.empty? then :object_nl
                     elsif !@array_nl.empty? then :array_nl
                     elsif @ascii_only then :ascii_only
                     elsif @script_safe then :script_safe
                     elsif @allow_nan then :allow_nan
                     end
            raise ArgumentError, "#{option} cannot be used with rfc8785" if option
          end
          self
        end

        # Configure this State instance with the Hash _opts_, and return
        # itself.
        def configure(options)
          unless Hash == options
            if options.respond_to?(:to_hash)
              options = options.to_hash
            elsif options.respond_to?(:to_h)
              options = options.to_h
            end
          end
          _configure(**options)
        end
        alias merge configure

        # Defaults are the current values so that #configure only writes what it was given.
        private def _configure(
          indent: @indent, space: @space, space_before: @space_before, object_nl: @object_nl,
          array_nl: @array_nl, allow_nan: @allow_nan, as_json: @as_json, ascii_only: @ascii_only,
          sort_keys: @sort_keys, depth: @depth, buffer_initial_length: @buffer_initial_length,
          allow_duplicate_key: @allow_duplicate_key, script_safe: @script_safe, strict: @strict,
          max_nesting: @max_nesting, rfc8785: @rfc8785
        )
          depth = depth ? nesting_config("depth", depth) : 0

          if max_nesting && !(Integer === max_nesting)
            raise TypeError, ":max_nesting must be `false` or an Integer, got: #{max_nesting.class}"
          end

          max_nesting = max_nesting ? nesting_config("max_nesting", max_nesting) : 0

          @indent = string_config(:indent, indent)
          @space = string_config(:space, space)
          @space_before = string_config(:space_before, space_before)
          @object_nl = string_config(:object_nl, object_nl)
          @array_nl = string_config(:array_nl, array_nl)
          @allow_nan = allow_nan || false
          if as_json
            self.as_json = as_json
          else
            @as_json = false
          end
          @ascii_only = ascii_only || false
          self.sort_keys = sort_keys
          @depth = depth
          @buffer_initial_length = buffer_initial_length
          @allow_duplicate_key = allow_duplicate_key
          @script_safe = script_safe
          @strict = strict
          @max_nesting = max_nesting
          self.rfc8785 = rfc8785

          validate_rfc8785
        end

        def allow_duplicate_key? # :nodoc:
          @allow_duplicate_key
        end

        # Returns the configuration instance variables as a hash, that can be
        # passed to the configure method.
        def to_h
          {
            indent: @indent,
            space: @space,
            space_before: @space_before,
            object_nl: @object_nl,
            array_nl: @array_nl,
            as_json: @as_json,
            allow_nan: @allow_nan,
            ascii_only: @ascii_only,
            max_nesting: @max_nesting,
            script_safe: @script_safe,
            strict: @strict,
            depth: @depth,
            buffer_initial_length: @buffer_initial_length,
            sort_keys: @sort_keys,
            allow_duplicate_key: @allow_duplicate_key,
            rfc8785: @rfc8785,
          }
        end

        alias to_hash to_h

        # Generates a valid JSON document from object +obj+ and
        # returns the result. If no valid JSON document can be
        # created this method raises a
        # GeneratorError exception.
        def generate(obj, anIO = nil)
          return dup.generate(obj, anIO) if frozen?

          depth = @depth
          validate_rfc8785
          if @indent.empty? and @space.empty? and @space_before.empty? and @object_nl.empty? and @array_nl.empty? and
              !@ascii_only and !@script_safe and @max_nesting == 0 and (!@strict || Symbol === obj) and !@sort_keys
            result = generate_json(obj, ''.dup)
          elsif @strict && !Generator.native_type?(obj)
            result = Generator.strict_object_to_json(obj, self)
          elsif obj.respond_to?(:to_json)
            result = obj.to_json(self)
          else
            result = Generator.string_to_json(String(obj.to_s), self, nil, true)
          end

          JSON::TruffleRuby::Generator.valid_utf8?(result) or raise GeneratorError.new(
            "source sequence #{result.inspect} is illegal/malformed utf-8",
            obj
          )
          if anIO
            anIO.write(result)
            anIO
          else
            result
          end
        ensure
          @depth = depth unless frozen?
        end

        # Handles @allow_nan, @buffer_initial_length, other ivars must be the default value (see above)
        private def generate_json(obj, buf)
          case obj
          when Hash
            buf << '{'
            first = true
            key_type = nil
            if @rfc8785
              obj = State.rfc8785_sort_keys_proc.call(obj, @strict, @as_json)
            elsif @sort_keys
              obj = @sort_keys.call(obj)
            end
            obj.each_pair do |k,v|
              if first
                if ::String == k.class || ::Symbol == k.class
                  key_type = k.class
                elsif !@allow_duplicate_key
                  JSON.send(:on_mixed_keys_hash, obj)
                end
              else
                if key_type && !@allow_duplicate_key && key_type != k.class
                  key_type = nil # stop checking
                  JSON.send(:on_mixed_keys_hash, obj)
                end
                buf << ','
              end

              key_str = k.to_s
              if key_str.class == String
                fast_serialize_string(key_str, buf)
              elsif key_str.is_a?(String)
                generate_json(key_str, buf)
              else
                raise TypeError, "#{k.class}#to_s returns an instance of #{key_str.class}, expected a String"
              end

              buf << ':'
              generate_json(v, buf)
              first = false
            end
            buf << '}'
          when Array
            buf << '['
            first = true
            obj.each do |e|
              buf << ',' unless first
              generate_json(e, buf)
              first = false
            end
            buf << ']'
          when String
            if obj.class == String
              fast_serialize_string(obj, buf)
            else
              buf << obj.to_json(self)
            end
          when Integer
            buf << (@rfc8785 ? State.rfc8785_number_formatter_proc.call(obj) : obj.to_s)
          when Symbol
            if @strict
              fast_serialize_string(obj.name, buf)
            else
              buf << obj.to_json(self)
            end
          else
            # Note: Float is handled this way since Float#to_s is slow anyway
            if obj.respond_to?(:to_json)
              buf << obj.to_json(self)
            else
              buf << Generator.string_to_json(String(obj.to_s), self, nil, true)
            end
          end
        end

        # Assumes !@ascii_only, !@script_safe
        private def fast_serialize_string(string, buf) # :nodoc:
          buf << '"'
          unless string.encoding == ::Encoding::UTF_8
            begin
              string = string.encode(::Encoding::UTF_8)
            rescue Encoding::UndefinedConversionError => error
              raise GeneratorError.new(error.message, string)
            end
          end
          raise GeneratorError.new("source sequence is illegal/malformed utf-8", string) unless string.valid_encoding?

          if /["\\\x0-\x1f]/.match?(string)
            buf << string.gsub(/["\\\x0-\x1f]/, MAP)
          else
            buf << string
          end
          buf << '"'
        end
      end

      module GeneratorMethods
        module Object
          # Converts this object to a string (calling #to_s), converts
          # it to a JSON string, and returns the result. This is a fallback, if no
          # special method #to_json was defined for some object.
          def to_json(state = nil, *)
            state = State.from_state(state) if state
            if state&.strict?
              Generator.strict_object_to_json(self, state) unless Generator.native_type?(self)
            else
              to_s.to_json
            end
          end
        end

        module Hash
          # Returns a JSON string containing a JSON object, that is unparsed from
          # this Hash instance.
          # _state_ is a JSON::State object, that can also be used to configure the
          # produced JSON string output further.
          # _depth_ is used to find out nesting depth, to indent accordingly.
          def to_json(state = nil, *)
            state = State.from_state(state)
            depth = state.depth
            begin
              state.check_max_nesting
              json_transform(state)
            ensure
              state.depth = depth
            end
          end

          private

          def json_transform(state)
            depth = state.depth += 1

            if empty?
              state.depth -= 1
              return +'{}'
            end

            delim = ",#{state.object_nl}"
            result = "{#{state.object_nl}"
            first = true
            first_key_class = nil
            check_keys = false
            converted_keys = nil
            indent = !state.object_nl.empty?
            hash = self

            if state.rfc8785?
              hash = State.rfc8785_sort_keys_proc.call(hash, state.strict?, state.as_json)
            elsif state.sort_keys
              hash = state.sort_keys.call(hash)
            end

            hash.each { |key, value|
              original_key = key
              converted = !(::String == key.class || ::Symbol == key.class)
              if first
                first_key_class = key.class
              else
                check_keys = true if first_key_class != key.class
                result << delim
              end
              result << state.indent * depth if indent

              if state.strict?
                if state.as_json && (!Generator.native_key?(key) || !Generator.valid_encoding?(key))
                  converted = true
                  key = state.as_json.call(key, true)

                  if !key.equal?(original_key) && Generator.native_key?(key) && !Generator.valid_encoding?(key)
                    raise GeneratorError.new("source sequence is illegal/malformed utf-8", key)
                  end
                end

                unless Generator.native_key?(key)
                  raise GeneratorError.new("#{key.class} not allowed as object key in JSON", key)
                end

                unless Generator.valid_encoding?(key)
                  if key.encoding == ::Encoding::UTF_8
                    raise GeneratorError.new("source sequence is illegal/malformed utf-8", key)
                  end
                  # convert it like String#to_json does, without calling as_json again
                  begin
                    key = key.to_s.encode(::Encoding::UTF_8)
                  rescue ::EncodingError => error
                    raise GeneratorError.new(error.message, key)
                  end
                end
              end

              key_str = key.to_s
              if key_str.is_a?(String)
                key_json = key_str.to_json(state)
              else
                raise TypeError, "#{key.class}#to_s returns an instance of #{key_str.class}, expected a String"
              end

              if converted
                check_keys = true
                (converted_keys ||= {}.compare_by_identity)[original_key] = key_str unless state.allow_duplicate_key?
              end

              result = "#{result}#{key_json}#{state.space_before}:#{state.space}"
              if state.strict? && !Generator.native_type?(value)
                if state.as_json
                  value = state.as_json.call(value, false)
                  unless Generator.native_type?(value)
                    raise GeneratorError.new("#{value.class} returned by #{state.as_json} not allowed in JSON", value)
                  end
                  result << value.to_json(state)
                  state.depth = depth
                else
                  raise GeneratorError.new("#{value.class} not allowed in JSON", value)
                end
              elsif value.respond_to?(:to_json)
                result << value.to_json(state)
                state.depth = depth
              else
                result << %{"#{String(value)}"}
              end
              first = false
            }
            JSON.send(:on_mixed_keys_hash, hash, converted_keys) if check_keys && !state.allow_duplicate_key?
            depth -= 1
            unless first
              result << state.object_nl
              result << state.indent * depth if indent
            end
            result << '}'
            result
          end
        end

        module Array
          # Returns a JSON string containing a JSON array, that is unparsed from
          # this Array instance.
          # _state_ is a JSON::State object, that can also be used to configure the
          # produced JSON string output further.
          def to_json(state = nil, *)
            state = State.from_state(state)
            depth = state.depth
            begin
              state.check_max_nesting
              json_transform(state)
            ensure
              state.depth = depth
            end
          end

          private

          def json_transform(state)
            depth = state.depth += 1

            if empty?
              state.depth -= 1
              return +'[]'
            end

            result = '['.dup
            if state.array_nl.empty?
              delim = ","
            else
              result << state.array_nl
              delim = ",#{state.array_nl}"
            end

            first = true
            indent = !state.array_nl.empty?
            each { |value|
              result << delim unless first
              result << state.indent * depth if indent
              if state.strict? && !Generator.native_type?(value)
                if state.as_json
                  value = state.as_json.call(value, false)
                  unless Generator.native_type?(value)
                    raise GeneratorError.new("#{value.class} returned by #{state.as_json} not allowed in JSON", value)
                  end
                  result << value.to_json(state)
                else
                  raise GeneratorError.new("#{value.class} not allowed in JSON", value)
                end
              elsif value.respond_to?(:to_json)
                result << value.to_json(state)
                state.depth = depth
              else
                result << %{"#{String(value)}"}
              end
              first = false
            }
            depth -= 1
            result << state.array_nl
            result << state.indent * depth if indent
            result << ']'
          end
        end

        module Integer
          # Returns a JSON string representation for this Integer number.
          def to_json(state = nil, *)
            if state && State.from_state(state).rfc8785?
              State.rfc8785_number_formatter_proc.call(self)
            else
              to_s
            end
          end
        end

        module Float
          # Returns a JSON string representation for this Float number.
          def to_json(state = nil, *args)
            state = State.from_state(state)

            if infinite? || nan?
              if state.allow_nan?
                to_s
              elsif state.strict? && state.as_json
                casted_value = state.as_json.call(self, false)

                if casted_value.equal?(self)
                  raise GeneratorError.new("#{self} not allowed in JSON", self)
                end
                unless Generator.native_type?(casted_value)
                  raise GeneratorError.new("#{casted_value.class} returned by #{state.as_json} not allowed in JSON", casted_value)
                end

                state.check_max_nesting
                state.depth += 1
                result = casted_value.to_json(state, *args)
                state.depth -= 1
                result
              else
                raise GeneratorError.new("#{self} not allowed in JSON", self)
              end
            elsif state.rfc8785?
              State.rfc8785_number_formatter_proc.call(self)
            else
              to_s
            end
          end
        end

        module Symbol
          def to_json(state = nil, *args)
            state = State.from_state(state)
            if state.strict?
              name.to_json(state, *args)
            else
              super
            end
          end
        end

        module String
          # This string should be encoded with UTF-8 A call to this method
          # returns a JSON string encoded with UTF16 big endian characters as
          # \u????.
          def to_json(state = nil, *args)
            Generator.string_to_json(self, State.from_state(state), args, true)
          end
        end

        module TrueClass
          # Returns a JSON string for true: 'true'.
          def to_json(*) +'true' end
        end

        module FalseClass
          # Returns a JSON string for false: 'false'.
          def to_json(*) +'false' end
        end

        module NilClass
          # Returns a JSON string for nil: 'null'.
          def to_json(*) +'null' end
        end
      end
    end
  end
end
