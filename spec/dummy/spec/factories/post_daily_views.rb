# frozen_string_literal: true

FactoryBot.define do
  factory :post_daily_view do
    post

    sequence(:date) { |n| Date.current - n }
  end
end
