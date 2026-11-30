# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'atomic_counter_cache' do # rubocop:disable RSpec/DescribeClass
  let(:post) { create(:post, updated_at: 1.day.ago) }

  # Adds a comment to the post in the database, as another process would, leaving the post's count stale
  def add_comment_elsewhere
    create(:comment, post: Post.find(post.id))
  end

  it 'is enabled by config.active_record.atomic_counter_cache' do
    expect(ActiveRecord.atomic_counter_cache).to be(true)
  end

  context 'when enabled' do
    it 'assigns the count from the database when a comment is created' do
      add_comment_elsewhere
      create(:comment, post:)

      expect(post).to have_attributes(comments_count: 2, comments_count_changed?: false)
    end

    it 'assigns the count from the database when a comment is destroyed' do
      comment = create(:comment, post:)
      add_comment_elsewhere
      comment.destroy!

      expect(post.comments_count).to eq(1)
    end

    context 'when comments are deleted through the association' do
      before(:each) do
        create(:comment, post:)
        post.comments.load
        Post.where(id: post.id).update_all(comments_count: 5) # rubocop:disable Rails/SkipsModelValidations
      end

      it 'assigns the count from the database' do
        post.comments.delete_all(:delete_all)

        expect(post).to have_attributes(comments_count: 4, comments_count_changed?: false)
      end
    end

    it 'stores the count in the database' do
      add_comment_elsewhere
      create(:comment, post:)

      expect(post.reload.comments_count).to eq(2)
    end

    it 'touches the post (with touch on the association)', :aggregate_failures do
      create(:comment, post:)

      expect(post.updated_at).to be_within(1.minute).of(Time.current)
      expect(post).not_to be_updated_at_changed
    end

    it 'leaves the saved changes of the post as they were' do
      post.update!(title: 'Changed')
      create(:comment, post:)

      expect(post).to be_saved_change_to_title
    end

    it 'leaves unsaved changes to the post as they were' do
      post.title = 'Changed'
      create(:comment, post:)

      expect(post).to have_attributes(title: 'Changed', title_changed?: true)
    end

    it 'counts comments created with a new post' do
      new_post = build(:post)
      new_post.comments.build(body: 'First')
      new_post.save!

      expect([new_post.comments_count, new_post.reload.comments_count]).to eq([1, 1])
    end

    it 'does not raise when the post no longer exists' do
      comment = create(:comment, post:)
      Post.where(id: post.id).delete_all

      expect { comment.destroy! }.not_to raise_error
    end

    it 'destroys the post with its comments' do
      create(:comment, post:)

      expect { post.destroy! }.to change { Comment.count }.by(-1)
    end
  end

  context 'when disabled' do
    around(:each) do |example|
      ActiveRecord.atomic_counter_cache = false
      example.run
    ensure
      ActiveRecord.atomic_counter_cache = true
    end

    it 'increments the count of the post in memory, as Rails does' do
      add_comment_elsewhere
      create(:comment, post:)

      expect([post.comments_count, post.reload.comments_count]).to eq([1, 2])
    end
  end
end
