require 'metadata_timestamp'

module API
  module Entities
    # Presenter for the node headers added automatically
    class NodeHeaders < Grape::Entity
      expose :resource_digest
      expose :versions,
             as: :revision_history,
             unless: :is_version,
             using: API::Entities::Version,
             documentation: { is_array: true,
                              desc: 'Revision history of the envelope' }
      expose :created_at,
             documentation: { type: 'dateTime',
                              desc: 'Creation date' }
      expose :updated_at,
             documentation: { type: 'dateTime',
                              desc: 'Last modification date' }
      expose :deleted_at,
             documentation: { type: 'dateTime',
                              desc: 'Deletion date' }

      def created_at
        MetadataTimestamp.format(object.created_at)
      end

      def deleted_at
        MetadataTimestamp.format(object.deleted_at)
      end

      def updated_at
        MetadataTimestamp.format(object.updated_at)
      end
    end
  end
end
