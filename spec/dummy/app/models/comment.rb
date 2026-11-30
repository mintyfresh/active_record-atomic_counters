# frozen_string_literal: true

class Comment < ApplicationRecord
  belongs_to :post, counter_cache: true, touch: true, inverse_of: :comments

  validates :body, presence: true
end
