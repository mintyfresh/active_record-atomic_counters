# frozen_string_literal: true

class CreateComments < ActiveRecord::Migration[8.1]
  def change
    add_column :posts, :comments_count, :integer, null: false, default: 0

    # Without a foreign key constraint, so that posts can be deleted from under their comments
    create_table :comments do |t|
      t.belongs_to :post, null: false, foreign_key: false
      t.string :body, null: false
      t.timestamps
    end
  end
end
