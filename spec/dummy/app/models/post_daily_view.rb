# frozen_string_literal: true

# Has a composite primary key of `post_id` and `date`.
class PostDailyView < ApplicationRecord
  belongs_to :post, inverse_of: :daily_views
end
