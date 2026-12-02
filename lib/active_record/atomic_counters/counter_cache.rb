# typed: true
# frozen_string_literal: true

module ActiveRecord
  # Whether counter caches assign the new values of counters from the database (with RETURNING) to loaded records.
  # Otherwise `increment!` updates the counters in the database by the increment, but assigns the records their
  # counters' values in memory plus the increment (which are stale if the counters were changed elsewhere).
  # Set by `config.active_record.atomic_counter_cache`. Applies to models which include `ActiveRecord::AtomicCounters`.
  singleton_class.attr_accessor :atomic_counter_cache
  self.atomic_counter_cache = false

  module AtomicCounters
    # Counter caches are updated in the database by the associations which cache them, through their loaded records
    # (with `increment!`) where they have them, or otherwise by id (without assigning the counters to any records).
    # The updates through loaded records are replaced, where enabled (see `ActiveRecord.atomic_counter_cache`).
    module CounterCache
      # Updates the counter cache of the record which the record belongs to, when the record is created or destroyed.
      module BelongsToAssociation
      private

        #: (Integer by) -> void
        def update_counters(by)
          return super unless ActiveRecord.atomic_counter_cache && require_counter_update? && foreign_key_present?
          return super unless target.respond_to?(:_atomic_increment_counter_cache) && !stale_target?

          target._atomic_increment_counter_cache(reflection.counter_cache_column, by, touch: reflection.options[:touch])
        end
      end

      # Updates the counter cache of the record which owns the records, when they're deleted from the association.
      module HasManyAssociation
      private

        #: (Integer difference, ?ActiveRecord::Reflection::AssociationReflection reflection) -> void
        def update_counter(difference, reflection = reflection())
          return super unless ActiveRecord.atomic_counter_cache && reflection.has_cached_counter?
          return super unless owner.respond_to?(:_atomic_increment_counter_cache)

          owner._atomic_increment_counter_cache(reflection.counter_cache_column, difference, touch: nil)
        end
      end
    end
  end
end

ActiveSupport.on_load(:active_record) do
  ActiveRecord::Associations::BelongsToAssociation.prepend(ActiveRecord::AtomicCounters::CounterCache::BelongsToAssociation)
  ActiveRecord::Associations::HasManyAssociation.prepend(ActiveRecord::AtomicCounters::CounterCache::HasManyAssociation)
end
