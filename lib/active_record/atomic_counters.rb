# typed: true
# frozen_string_literal: true

require 'active_record'
require 'active_record/atomic_counters/version'
require 'active_record/atomic_counters/counter_cache'

module ActiveRecord
  # Increments and decrements counters of records in the database atomically, returning their new values
  # (eg. to number the records of a sequence, or to act on reaching a limit):
  #
  #   class ApplicationRecord < ActiveRecord::Base
  #     include ActiveRecord::AtomicCounters
  #   end
  #
  #   post.atomic_increment(:views_count)                     # => 11
  #   post.atomic_decrement(:stock, 2, touch: :restocked_at)  # => 8
  #
  #   Post.atomic_increment_counter(:views_count, 1)          # => 12
  #   Post.atomic_update_counters([1, 2], views_count: 1)     # => { 1 => { "views_count" => 13 }, 2 => ... }
  module AtomicCounters
    extend ActiveSupport::Concern

    class_methods do
      # Updates the counters of the records with the given ids in the database by the given amounts (as
      # `update_counters` does, including its `touch` option), and returns their new values: `{ counter => value }`
      # for one id, or `{ id => { counter => value } }` for an array of ids (an array of arrays, with a composite
      # primary key), keyed by the ids as given. Returns nil for ids which don't exist.
      #
      #: (untyped id, Hash[Symbol | String, untyped] counters) -> Hash[untyped, untyped]?
      def atomic_update_counters(id, counters)
        counters = counters.stringify_keys
        touch = counters.delete('touch')
        counters = counters.to_h { |counter, by| [atomic_counter_attribute_name(counter), by] }

        ids, many = atomic_counter_ids(id)
        relation = unscoped.where(primary_key => ids)
        rows = ids.empty? ? [] : _atomic_update_counters(relation, counters, atomic_counter_touch_attributes(touch))
        values = atomic_counter_values_by_id(ids, rows, counters.keys)

        many ? values : values[id]
      end

      # Increments a counter of the records with the given ids in the database by `by`, and returns its new values
      # (see `atomic_update_counters`): the new value for one id, or `{ id => value }` for an array of ids.
      #
      #: (Symbol | String counter, untyped id, ?by: Numeric, ?touch: bool | Symbol | Array[Symbol] | nil) -> untyped
      def atomic_increment_counter(counter, id, by: 1, touch: nil)
        values = atomic_update_counters(id, { counter => by, touch: })
        name = atomic_counter_attribute_name(counter)

        _ids, many = atomic_counter_ids(id)
        many ? values&.transform_values { |counters| counters&.fetch(name) } : values&.fetch(name)
      end

      # Decrements a counter of the records with the given ids in the database by `by`, and returns its new values
      # (see `atomic_increment_counter`).
      #
      #: (Symbol | String counter, untyped id, ?by: Numeric, ?touch: bool | Symbol | Array[Symbol] | nil) -> untyped
      def atomic_decrement_counter(counter, id, by: 1, touch: nil)
        atomic_increment_counter(counter, id, by: -by, touch:)
      end

      # Updates the counters of the records matching the relation, and returns their primary keys and the new
      # values of the counters (with UPDATE ... RETURNING).
      #
      #: (ActiveRecord::Relation relation, Hash[String, Numeric] counters, Hash[String, Time] touch_attributes)
      #|   -> Array[Hash[String, untyped]]
      def _atomic_update_counters(relation, counters, touch_attributes) # :nodoc:
        columns = Array(primary_key) | counters.keys
        statement = build_atomic_counters_statement(relation, counters, touch_attributes)

        result = with_connection do |connection|
          sql = connection.unprepared_statement { connection.to_sql(statement) }
          sql = "#{sql} RETURNING #{columns.map { |column| connection.quote_column_name(column) }.join(', ')}"

          connection.exec_query(sql, "#{name} Atomic Update Counters")
        end

        result.rows.map do |row|
          columns.zip(row).to_h { |column, value| [column, type_for_attribute(column).deserialize(value)] }
        end
      end

    private

      #: (Symbol | String counter) -> String
      def atomic_counter_attribute_name(counter)
        name = attribute_aliases[counter.to_s] || counter.to_s
        has_attribute?(name) or raise ActiveModel::MissingAttributeError, "can't increment unknown attribute `#{name}`"

        name
      end

      # As `update_counters` does, an array is many ids (an array of arrays, with a composite primary key).
      #
      #: (untyped id) -> [Array[untyped], bool]
      def atomic_counter_ids(id)
        many = composite_primary_key? ? id.is_a?(Array) && id.first.is_a?(Array) : id.is_a?(Array)

        [many ? id : [id], many]
      end

      # Keys the counters of the updated rows by the ids as given, with nil for ids which weren't updated.
      #
      #: (Array[untyped] ids, Array[Hash[String, untyped]] rows, Array[String] counters)
      #|   -> Hash[untyped, Hash[String, untyped]?]
      def atomic_counter_values_by_id(ids, rows, counters)
        primary_key = Array(self.primary_key)
        values_by_id = rows.to_h { |row| [row.values_at(*primary_key), row.slice(*counters)] }

        ids.index_with { |id| values_by_id[atomic_counter_cast_id(id)] }
      end

      # Casts an id as given to match the primary key read from the database (eg. "1" to 1).
      #
      #: (untyped id) -> Array[untyped]
      def atomic_counter_cast_id(id)
        Array(primary_key).zip(Array(id)).map { |column, value| type_for_attribute(column).cast(value) }
      end

      #: (bool | Symbol | Array[Symbol] | nil touch) -> Hash[String, Time]
      def atomic_counter_touch_attributes(touch)
        return {} unless touch

        touch_attributes_with_time(*(touch == true ? [] : Array(touch)))
      end

      # Updates counters from 0 if they're NULL, as `update_counters` does.
      #
      #: (ActiveRecord::Relation relation, Hash[String, Numeric] counters, Hash[String, Time] touch_attributes)
      #|   -> Arel::UpdateManager
      def build_atomic_counters_statement(relation, counters, touch_attributes)
        assignments = counters.map { |counter, by| [arel_table[counter], atomic_counter_increment(counter, by)] }
        touch_attributes.each do |attribute, time|
          assignments << [arel_table[attribute], predicate_builder.build_bind_attribute(attribute, time)]
        end

        statement = Arel::UpdateManager.new(arel_table)
        statement.set(assignments)
        statement.wheres = relation.arel.constraints
        statement
      end

      # As `update_counters` does, with the absolute value bound, for unsigned columns.
      #
      #: (String counter, Numeric by) -> Arel::Nodes::Node
      def atomic_counter_increment(counter, by)
        increment = predicate_builder.build_bind_attribute(counter, by.abs)
        value = arel_table.coalesce(arel_table[counter], 0)

        (by.negative? ? value - increment : value + increment).expr
      end
    end

    # Increments a counter of the record in the database by `by`, and returns its new value (also assigned to the
    # record). Unlike `increment!` (which assigns the record its value in memory plus the increment, which is stale if
    # the counter was changed elsewhere), the value returned is the one stored by this increment.
    #
    # Timestamps aren't touched unless given `touch` (as `update_counters` takes it): the record's timestamps (`true`),
    # or its timestamps along with the given attributes (a symbol or an array).
    # Callbacks and validations are skipped, and unsaved changes to other attributes are kept.
    # The changes are recorded as the record's saved changes (see `saved_changes`), as a save would.
    # Raises `ActiveRecord::RecordNotFound` if the record no longer exists.
    #
    # New records are incremented in memory, without saving them (as `increment` would).
    #
    #: (Symbol | String counter, ?Numeric by, ?touch: bool | Symbol | Array[Symbol] | nil) -> Numeric
    def atomic_increment(counter, by = 1, touch: nil)
      model = self.class
      name = model.send(:atomic_counter_attribute_name, counter)
      return increment(name, by)[name] if new_record?

      touch_attributes = model.send(:atomic_counter_touch_attributes, touch)
      value = atomic_increment_in_database(name, by, touch_attributes)

      value.nil? and raise RecordNotFound.new(
        "Couldn't find #{model.name} with #{_query_constraints_hash.inspect}", model.name, model.primary_key, id
      )

      apply_atomic_counter_changes(name, by, value, touch_attributes)
      _read_attribute(name)
    end

    # Decrements a counter of the record in the database by `by`, and returns its new value
    # (see `atomic_increment`).
    #
    #: (Symbol | String counter, ?Numeric by, ?touch: bool | Symbol | Array[Symbol] | nil) -> Numeric
    def atomic_decrement(counter, by = 1, touch: nil)
      atomic_increment(counter, -by, touch:)
    end

    # Increments a counter cache of the record in the database (for `atomic_counter_cache`), assigning its new value
    # and touched timestamps without leaving them changed. Unlike `atomic_increment`, its saved changes are left as
    # they were (as `increment!` does), since counter caches are updated within the saves of other records (which may
    # be within the record's own save, eg. by autosaving its associations). Does nothing if the record no longer
    # exists (as `increment!` does).
    #
    #: (String counter, Numeric by, touch: bool | Symbol | Array[Symbol] | nil) -> void
    def _atomic_increment_counter_cache(counter, by, touch:) # :nodoc:
      return increment(counter, by) if new_record?

      touch_attributes = self.class.send(:atomic_counter_touch_attributes, touch)
      value = atomic_increment_in_database(counter, by, touch_attributes)
      return if value.nil?

      { counter => value, **touch_attributes }.each do |attribute, attribute_value|
        _write_attribute(attribute, attribute_value)
        clear_attribute_change(attribute)
      end
    end

  private

    # Returns the new value of the counter, or nil if the record no longer exists.
    #
    #: (String name, Numeric by, Hash[String, Time] touch_attributes) -> untyped
    def atomic_increment_in_database(name, by, touch_attributes)
      model = self.class
      relation = model.unscoped.where(_query_constraints_hash)

      model._atomic_update_counters(relation, { name => by }, touch_attributes).first&.fetch(name)
    end

    # Assigns the updated attributes without leaving them changed, and records their changes as the record's
    # saved changes (see `saved_changes`), as if only they had been saved. Unlike `changes_applied`,
    # unsaved changes to other attributes are left unsaved (rather than recorded as saved, without having been saved).
    #
    #: (String name, Numeric by, untyped value, Hash[String, Time] touch_attributes) -> void
    def apply_atomic_counter_changes(name, by, value, touch_attributes)
      changes = { name => [value - by, value] }
      touch_attributes.each { |attribute, time| changes[attribute] = [_read_attribute(attribute), time] }

      saved_attributes = @attributes.map(&:forgetting_assignment)

      changes.each do |attribute, (previous_value, new_value)|
        saved_attributes[attribute] = saved_attributes[attribute].with_cast_value(previous_value).forgetting_assignment
        saved_attributes.write_from_user(attribute, new_value)

        _write_attribute(attribute, new_value)
        clear_attribute_change(attribute)
      end

      # Read by `saved_changes`, `previous_changes` and `saved_change_to_attribute?` (see `ActiveModel::Dirty`)
      @mutations_before_last_save = ActiveModel::AttributeMutationTracker.new(saved_attributes)
    end
  end
end
