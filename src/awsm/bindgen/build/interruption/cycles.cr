module Awsm::Bindgen
  class Interruption
    # :nodoc:
    # Finds the nodes of a graph that are part of a cycle.
    module Cycles
      # Returns the set of node indices in *edges* that belong to at least one cycle.
      #
      # *edges* maps each node index to the nodes it leads to. Uses an iterative
      # implementation of Tarjan's strongly connected components algorithm so large
      # call graphs do not overflow the stack.
      def self.find(edges : Array(Array(UInt32))) : Set(UInt32)
        found = Set(UInt32).new
        order = Array.new(edges.size, 0)
        lowest = Array.new(edges.size, 0)
        count = 0
        # What has been visited, but may be in a cycle with something else.
        open = [] of UInt32
        opened = Set(UInt32).new
        # The current path, and which edge of each of its nodes is next.
        path = [] of {UInt32, Int32}
        edges.each_index do |start|
          path << {start.to_u32, 0} if order[start] == 0
          while step = path.pop?
            node, next_edge = step
            if next_edge == 0
              order[node] = lowest[node] = (count += 1)
              open << node
              opened << node
            end
            if other = edges[node][next_edge]?
              path << {node, next_edge + 1}
              if order[other] == 0
                path << {other, 0}
              elsif opened.includes?(other)
                lowest[node] = Math.min(lowest[node], order[other])
              end
              next
            end
            path.last?.try { |parent, _| lowest[parent] = Math.min(lowest[parent], lowest[node]) }
            next unless lowest[node] == order[node]
            group = open.pop(open.size - open.rindex!(node))
            opened.subtract(group)
            found.concat(group) if group.size > 1 || edges[node].includes?(node)
          end
        end
        found
      end
    end
  end
end
