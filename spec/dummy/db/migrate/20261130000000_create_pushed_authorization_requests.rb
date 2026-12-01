# frozen_string_literal: true

class CreatePushedAuthorizationRequests < ActiveRecord::Migration[5.0]
  def change
    create_table :oauth_pushed_authorization_requests do |t|
      t.references :application,         null: false
      t.string     :reference,           null: false
      t.text       :authorization_params, null: false
      t.datetime   :expires_at,          null: false
      t.datetime   :created_at,          null: false
    end

    add_index :oauth_pushed_authorization_requests, :reference, unique: true
    add_index :oauth_pushed_authorization_requests, :expires_at

    # RFC 9126 §6: locally administered and client-metadata PAR policies.
    add_column :oauth_applications, :require_pushed_authorization_requests, :boolean, null: false, default: false
    add_column :oauth_applications, :client_id_metadata_require_pushed_authorization_requests,
               :boolean, null: false, default: false
  end
end
