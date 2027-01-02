# Crystal's standard library has an `expect_raises` for WebAssembly that ignores
# its block, so specs would pass without testing anything. This is the usual one.
macro finished
  {% if @top_level.has_constant?(:Spec) %}
    # :nodoc:
    module Spec::Expectations
      # Asserts that the yielded block raises an exception of type *klass* optionally matching *message*.
      def expect_raises(klass : T.class, message : String | Regex | Nil = nil, file = __FILE__, line = __LINE__, &) forall T
        begin
          yield
        rescue error : T
          # Failures of specs only count when they are what is expected.
          raise error if error.is_a?(Spec::AssertionFailed) && klass != Spec::AssertionFailed
          raise error if error.is_a?(Spec::NestingSpecError) && klass != Spec::NestingSpecError
          text = error.to_s
          matches = case message
                    in Regex  then text.matches?(message)
                    in String then text.includes?(message)
                    in Nil    then true
                    end
          fail "Expected #{klass} with message #{message.inspect}\n     got #{error.class} with message: #{text.inspect}", file, line unless matches
          return error
        rescue error
          fail "Expected #{klass}\n     got #{error.class} with message: #{error.to_s.inspect}", file, line
        end
        fail "Expected #{klass} but nothing was raised", file, line
      end
    end
  {% end %}
end
