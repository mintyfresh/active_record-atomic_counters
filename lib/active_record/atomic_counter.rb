# typed: true
# frozen_string_literal: true

require 'active_record'
require 'active_record/atomic_counter/version'

module ActiveRecord
  # Increments and decrements counters of records in the database atomically, returning their new values
  # (eg. to number the records of a sequence, or to act on reaching a limit):
  #
  #   class ApplicationRecord < ActiveRecord::Base
  #     include ActiveRecord::AtomicCounter
  #   end
  #
  #   post.atomic_increment(:views_count)                     # => 11
  #   post.atomic_decrement(:stock, 2, touch: :restocked_at)  # => 8
  module AtomicCounter
    # Increments a counter of the record in the database by `by`, and returns its new value (also assigned to the
    # record). Unlike `increment!`, the counter is incremented from its value in the database rather than the
    # record's, so concurrent increments aren't lost, and the value returned is the one stored by this increment.
    #
    # `touch` touches the record's timestamps (`true`), along with the given attributes (a symbol or an array),
    # or not at all (`false`). Callbacks and validations are skipped, and unsaved changes to other attributes are kept.
    # Raises `ActiveRecord::RecordNotFound` if the record no longer exists.
    #
    # New records are incremented in memory, without saving them (as `increment` would).
    #
    #: (Symbol | String counter, ?Numeric by, ?touch: bool | Symbol | Array[Symbol]) -> Numeric
    def atomic_increment(counter, by = 1, touch: true)
      name = self.class.attribute_aliases[counter.to_s] || counter.to_s
      has_attribute?(name) or raise ActiveModel::MissingAttributeError, "can't increment unknown attribute `#{name}`"

      return increment(name, by)[name] if new_record?

      touch_attributes = atomic_counter_touch_attributes(touch)
      value = increment_counter_in_database(name, by, touch_attributes)

      changes = { name => [value - by, value] }
      touch_attributes.each { |attribute, time| changes[attribute] = [_read_attribute(attribute), time] }
      apply_atomic_counter_changes(changes)

      _read_attribute(name)
    end

    # Decrements a counter of the record in the database by `by`, and returns its new value
    # (see `atomic_increment`).
    #
    #: (Symbol | String counter, ?Numeric by, ?touch: bool | Symbol | Array[Symbol]) -> Numeric
    def atomic_decrement(counter, by = 1, touch: true)
      atomic_increment(counter, -by, touch:)
    end

  private

    # Assigns the updated attributes without leaving them changed, and records their changes as the record's
    # saved changes (see `saved_changes`), as if only they had been saved. Unlike `changes_applied`,
    # unsaved changes to other attributes are left unsaved (rather than recorded as saved, without having been saved).
    #
    #: (Hash[String, [untyped, untyped]] changes) -> void
    def apply_atomic_counter_changes(changes)
      saved_attributes = @attributes.map(&:forgetting_assignment)

      changes.each do |attribute, (previous_value, value)|
        saved_attributes[attribute] = saved_attributes[attribute].with_cast_value(previous_value).forgetting_assignment
        saved_attributes.write_from_user(attribute, value)

        _write_attribute(attribute, value)
        clear_attribute_change(attribute)
      end

      # Read by `saved_changes`, `previous_changes` and `saved_change_to_attribute?` (see `ActiveModel::Dirty`)
      @mutations_before_last_save = ActiveModel::AttributeMutationTracker.new(saved_attributes)
    end

    #: (bool | Symbol | Array[Symbol] touch) -> Hash[String, Time]
    def atomic_counter_touch_attributes(touch)
      return {} unless touch

      self.class.touch_attributes_with_time(*(touch == true ? [] : Array(touch)))
    end

    # Updates the counter with RETURNING where it's supported, otherwise reads it back within the same transaction
    # (where the row is locked by the UPDATE, so the value read is the one it stored).
    #
    #: (String name, Numeric by, Hash[String, Time] touch_attributes) -> untyped
    def increment_counter_in_database(name, by, touch_attributes)
      model = self.class
      relation = model.unscoped.where(_query_constraints_hash)
      statement = build_counter_increment_statement(relation, name, by, touch_attributes)

      value = model.with_connection do |connection|
        if update_returning_supported?(connection)
          update_counter_returning(connection, statement, name)
        else
          model.transaction { connection.update(statement, "#{model.name} Atomic Increment") && relation.pick(name) }
        end
      end

      value.nil? and raise RecordNotFound.new(
        "Couldn't find #{model.name} with #{_query_constraints_hash.inspect}", model.name, model.primary_key, id
      )

      value
    end

    # MySQL doesn't support UPDATE ... RETURNING, though MariaDB supports INSERT ... RETURNING.
    #
    #: (ActiveRecord::ConnectionAdapters::AbstractAdapter connection) -> bool
    def update_returning_supported?(connection)
      connection.supports_insert_returning? && !connection.respond_to?(:mariadb?)
    end

    #: (ActiveRecord::ConnectionAdapters::AbstractAdapter connection, Arel::UpdateManager statement, String name)
    #|   -> untyped
    def update_counter_returning(connection, statement, name)
      model = self.class
      sql = connection.unprepared_statement { connection.to_sql(statement) }
      sql = "#{sql} RETURNING #{connection.quote_column_name(name)}"

      result = connection.exec_query(sql, "#{model.name} Atomic Increment")
      result.rows.empty? ? nil : model.type_for_attribute(name).deserialize(result.rows.first.first)
    end

    # Increments the counter from 0 if it's NULL, as `update_counters` does.
    #
    #: (ActiveRecord::Relation relation, String name, Numeric by, Hash[String, Time] touch_attributes)
    #|   -> Arel::UpdateManager
    def build_counter_increment_statement(relation, name, by, touch_attributes)
      model = self.class
      table = model.arel_table
      increment = model.predicate_builder.build_bind_attribute(name, by.abs)
      counter = table.coalesce(table[name], 0)

      assignments = [[table[name], (by.negative? ? counter - increment : counter + increment).expr]]
      touch_attributes.each do |attribute, time|
        assignments << [table[attribute], model.predicate_builder.build_bind_attribute(attribute, time)]
      end

      statement = Arel::UpdateManager.new(table)
      statement.set(assignments)
      statement.wheres = relation.arel.constraints
      statement
    end
  end
end
