require 'envelope_metadata'

RSpec.describe EnvelopeMetadata, type: :model do
  let(:envelope) do
    with_versioning do
      create(:envelope, :from_cer)
    end
  end

  before do
    with_versioning do
      PaperTrail.request.whodunnit = 'metadata-spec-user'
      envelope.update!(envelope_version: '2.0.0')
    ensure
      PaperTrail.request.whodunnit = nil
    end
  end

  it 'matches the metadata design representation' do
    payload = described_class.from_envelope(envelope).as_json

    expect(payload).to include(
      envelope_community: envelope.envelope_community_name,
      envelope_id: envelope.envelope_id,
      envelope_ceterms_ctid: envelope.envelope_ceterms_ctid,
      envelope_ctdl_type: envelope.envelope_ctdl_type,
      envelope_type: envelope.envelope_type,
      envelope_version: envelope.envelope_version,
      publisher_id: envelope.publisher_id,
      secondary_publisher_id: envelope.secondary_publisher_id,
      resource_publish_type: envelope.resource_publish_type,
      owned_by: envelope.organization&._ctid,
      published_by: envelope.publishing_organization&._ctid,
      changed: false,
      updated_at: envelope.updated_at.utc.iso8601,
      last_verified_on: envelope.last_verified_on.iso8601
    )
    expect(payload.fetch(:node_headers)).to include(
      :resource_digest,
      :revision_history,
      :created_at,
      :updated_at,
      :deleted_at
    )
    expect(payload.dig(:node_headers, :revision_history).last).to include(actor: 'metadata-spec-user')
    headers = payload.fetch(:node_headers)
    expect(headers.fetch(:created_at)).to eq(Time.zone.parse(envelope.decoded_node_headers.created_at).utc.iso8601)
    expect(headers.fetch(:updated_at)).to eq(Time.zone.parse(envelope.decoded_node_headers.updated_at).utc.iso8601)
    expect(headers.fetch(:deleted_at)).to be_nil
    headers.fetch(:revision_history).each do |version|
      expect(version.fetch(:created_at)).to match(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/)
    end
    expect(payload).not_to have_key(:decoded_resource)
    expect(payload).not_to have_key(:resource_format)
    expect(payload).not_to have_key(:resource_encoding)
  end

  it 'writes ISO 8601 timestamps into newly generated JWT node headers' do
    headers = envelope.reload.decoded_node_headers
    expect(headers.created_at).to eq(envelope.created_at.utc.iso8601)
    expect(headers.updated_at).to eq(envelope.updated_at.utc.iso8601)
    expect(headers.deleted_at).to be_nil
    expect(headers.versions.last.created_at).to eq(envelope.versions.last.created_at.utc.iso8601)
  end

  it 'normalizes legacy JWT header timestamps on read' do
    headers = Hashie::Mash.new(
      created_at: '2025-01-01 03:04:05 UTC',
      updated_at: '2025-01-02 03:04:05 +0200',
      deleted_at: '2025-01-03 03:04:05 UTC',
      versions: [{ created_at: '2025-01-02 03:04:05 UTC' }]
    )
    allow(envelope).to receive(:decoded_node_headers).and_return(headers)

    metadata = described_class.from_envelope(envelope).as_json.fetch(:node_headers)
    expect(metadata).to include(
      created_at: '2025-01-01T03:04:05Z',
      updated_at: '2025-01-02T01:04:05Z',
      deleted_at: '2025-01-03T03:04:05Z'
    )
    expect(metadata.fetch(:revision_history).first.fetch(:created_at)).to eq('2025-01-02T03:04:05Z')
  end
end
