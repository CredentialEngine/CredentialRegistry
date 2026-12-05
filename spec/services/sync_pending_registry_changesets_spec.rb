require 'sync_pending_registry_changesets'

RSpec.describe SyncPendingRegistryChangesets do # rubocop:todo RSpec/MultipleMemoizedHelpers
  let(:envelope_community) { create(:envelope_community, name: 'ce_registry') }
  let(:sync) do
    RegistryChangesetSync.find_or_initialize_by(envelope_community: envelope_community).tap do |record|
      record.update!(
        last_activity_at: Time.current,
        last_activity_version_id: cutoff_version_id,
        last_activity_resource_event_id: cutoff_resource_event_id,
        last_synced_version_id: nil,
        last_synced_resource_event_id: nil
      )
    end
  end
  let(:service) do
    described_class.new(
      envelope_community: envelope_community,
      cutoff_version_id: cutoff_version_id,
      cutoff_resource_event_id: cutoff_resource_event_id,
      sync: sync
    )
  end
  let(:s3_bucket) { double('s3_bucket') } # rubocop:todo RSpec/VerifiedDoubles
  let(:s3_resource) { double('s3_resource') } # rubocop:todo RSpec/VerifiedDoubles
  let(:uploaded_objects) { {} }
  let(:endpoint_response) { instance_double(Net::HTTPSuccess, code: '202') }
  let(:http_client) { instance_double(Net::HTTP) }
  let(:cutoff_version_id) { @cutoff_version_id }
  let(:cutoff_resource_event_id) { @cutoff_resource_event_id }

  before do
    with_versioning do
      @upload_envelope = create(:envelope, :from_cer, envelope_community: envelope_community)
      @delete_envelope = create(:envelope, :from_cer, envelope_community: envelope_community)
      @deleted_graph_payload = @delete_envelope.processed_resource.deep_dup
      @deleted_metadata_payload = EnvelopeMetadata.from_envelope(@delete_envelope).as_json.deep_stringify_keys
      @delete_envelope.destroy
    end

    @upload_resource = create(
      :envelope_resource,
      envelope: @upload_envelope,
      resource_id: 'ce-11111111-1111-1111-1111-111111111111',
      processed_resource: {
        '@id' => 'https://example.org/resources/alpha',
        '@type' => 'ceterms:Credential',
        'ceterms:ctid' => 'ce-11111111-1111-1111-1111-111111111111'
      }
    )
    @delete_resource_id = 'ce-22222222-2222-2222-2222-222222222222'
    @deleted_resource_payload = {
      '@context' => @upload_envelope.processed_resource['@context'],
      '@id' => 'https://example.org/resources/deleted',
      '@type' => 'ceterms:Credential',
      'ceterms:ctid' => @delete_resource_id
    }

    EnvelopeResourceSyncEvent.create!(
      envelope_community: envelope_community,
      resource_id: @upload_resource.resource_id,
      action: EnvelopeResourceSyncEvent::ACTIONS[:upsert]
    )
    EnvelopeResourceSyncEvent.create!(
      envelope_community: envelope_community,
      resource_id: @delete_resource_id,
      action: EnvelopeResourceSyncEvent::ACTIONS[:delete],
      payload: @deleted_resource_payload
    )

    @cutoff_version_id = EnvelopeVersion.maximum(:id)
    @cutoff_resource_event_id = EnvelopeResourceSyncEvent.maximum(:id)

    ENV.delete('AWS_ENDPOINT_URL_S3')
    ENV.delete('AWS_S3_FORCE_PATH_STYLE')
    ENV['AWS_REGION'] = 'us-east-1'
    ENV['REGISTRY_CHANGESET_SYNC_BUCKET'] = 'changesets'
    ENV['REGISTRY_CHANGESET_SYNC_ENDPOINT'] = 'https://receiver.example.test/registry/changesets'

    allow(Aws::S3::Resource).to receive(:new).and_return(s3_resource)
    allow(s3_resource).to receive(:bucket).with('changesets').and_return(s3_bucket)
    allow(Net::HTTP).to receive(:start).and_yield(http_client)
    allow(http_client).to receive(:request).and_return(endpoint_response)
    allow(endpoint_response).to receive(:is_a?).with(Net::HTTPSuccess).and_return(true)

    allow(s3_bucket).to receive(:object) do |key|
      object = double("s3_object:#{key}") # rubocop:todo RSpec/VerifiedDoubles
      allow(object).to receive(:put) { |args| uploaded_objects[key] = args }
      object
    end
  end

  after do
    ENV.delete('REGISTRY_CHANGESET_SYNC_BUCKET')
    ENV.delete('REGISTRY_CHANGESET_SYNC_ENDPOINT')
    ENV.delete('REGISTRY_CHANGESET_SYNC_ENDPOINT_RETRY_INTERVAL_SECONDS')
    ENV.delete('AWS_ENDPOINT_URL_S3')
    ENV.delete('AWS_S3_FORCE_PATH_STYLE')
  end


  it 'uses the standard AWS S3 endpoint when no custom endpoint is configured' do
    service.call

    expect(Aws::S3::Resource).to have_received(:new).with(region: 'us-east-1')
  end

  it 'uses a configured custom S3 endpoint when present' do
    ENV['AWS_ENDPOINT_URL_S3'] = 'http://minio:9000'
    ENV['AWS_S3_FORCE_PATH_STYLE'] = 'true'

    service.call

    expect(Aws::S3::Resource).to have_received(:new).with(
      region: 'us-east-1',
      endpoint: 'http://minio:9000',
      force_path_style: true
    )
  end

  it 'uploads exactly one ZIP for the completed debounce window' do
    service.call

    expect(uploaded_objects.keys).to contain_exactly(
      match(%r{\Ace_registry/changesets/.+\.zip\z})
    )
    expect(uploaded_objects.values.first.fetch(:content_type)).to eq('application/zip')
  end


  it 'posts the generated ZIP to the configured endpoint' do
    service.call

    expect(Net::HTTP).to have_received(:start).with(
      'receiver.example.test',
      443,
      use_ssl: true,
      open_timeout: 30,
      read_timeout: 30
    )
    expect(http_client).to have_received(:request) do |request|
      uploaded_zip = uploaded_objects.values.first.fetch(:body)

      expect(request).to be_a(Net::HTTP::Post)
      expect(request.path).to eq('/registry/changesets')
      expect(request['Content-Type']).to eq('application/zip')
      expect(request['X-Registry-Community']).to eq('ce_registry')
      expect(request['X-Registry-Changeset-Key']).to match(
        %r{\Ace_registry/changesets/.+\.zip\z}
      )
      expect(request.body).to eq(uploaded_zip)
    end
  end

  it 'retries endpoint delivery and closes the debounce window when all attempts fail' do
    allow(endpoint_response).to receive(:is_a?).with(Net::HTTPSuccess).and_return(false)
    allow(endpoint_response).to receive(:code).and_return('500')
    allow(service).to receive(:sleep)
    allow(MR.logger).to receive(:warn)
    allow(MR.logger).to receive(:error)
    allow(Airbrake).to receive(:notify)

    expect { service.call }.not_to raise_error

    expect(http_client).to have_received(:request).exactly(3).times
    expect(service).to have_received(:sleep).with(30).twice
    expect(MR.logger).to have_received(:warn).twice.with(
      match(/Registry changeset endpoint delivery attempt \d of 3 failed.*HTTP 500/)
    )
    expect(MR.logger).to have_received(:error).once.with(
      match(/Registry changeset endpoint delivery failed.*after 3 attempts.*HTTP 500/)
    )
    expect(Airbrake).to have_received(:notify).once.with(
      an_instance_of(RuntimeError)
    )
    expect(sync.reload.last_synced_version_id).to eq(cutoff_version_id)
    expect(sync.last_synced_resource_event_id).to eq(cutoff_resource_event_id)
  end

  it 'delivers on a retry after a transient endpoint failure' do
    allow(endpoint_response).to receive(:is_a?).with(Net::HTTPSuccess).and_return(false, true)
    allow(endpoint_response).to receive(:code).and_return('503')
    allow(service).to receive(:sleep)
    allow(MR.logger).to receive(:warn)
    allow(MR.logger).to receive(:error)
    allow(Airbrake).to receive(:notify)

    service.call

    expect(http_client).to have_received(:request).twice
    expect(service).to have_received(:sleep).with(30).once
    expect(MR.logger).not_to have_received(:error)
    expect(Airbrake).not_to have_received(:notify)
    expect(sync.reload.last_synced_version_id).to eq(cutoff_version_id)
    expect(sync.last_synced_resource_event_id).to eq(cutoff_resource_event_id)
  end

  it 'waits the configured interval between endpoint delivery retries' do
    ENV['REGISTRY_CHANGESET_SYNC_ENDPOINT_RETRY_INTERVAL_SECONDS'] = '7'
    allow(endpoint_response).to receive(:is_a?).with(Net::HTTPSuccess).and_return(false)
    allow(endpoint_response).to receive(:code).and_return('500')
    allow(service).to receive(:sleep)
    allow(MR.logger).to receive(:warn)
    allow(MR.logger).to receive(:error)
    allow(Airbrake).to receive(:notify)

    service.call

    expect(service).to have_received(:sleep).with(7).twice
  end

  it 'places upserts and deletes in the required ZIP folders' do
    service.call

    entries = zip_entries(uploaded_objects.values.first.fetch(:body))

    expect(entries.keys).to include(
      "upserts/graphs/#{@upload_envelope.envelope_ceterms_ctid.downcase}.json",
      "upserts/resources/#{@upload_resource.resource_id.downcase}.json",
      "upserts/metadata/#{@upload_envelope.envelope_ceterms_ctid.downcase}.json",
      "deletes/graphs/#{@delete_envelope.envelope_ceterms_ctid.downcase}.json",
      "deletes/resources/#{@delete_resource_id.downcase}.json",
      "deletes/metadata/#{@delete_envelope.envelope_ceterms_ctid.downcase}.json"
    )

    graph_delete_payload = JSON.parse(
      entries.fetch("deletes/graphs/#{@delete_envelope.envelope_ceterms_ctid.downcase}.json")
    )
    resource_delete_payload = JSON.parse(
      entries.fetch("deletes/resources/#{@delete_resource_id.downcase}.json")
    )
    metadata_delete_payload = JSON.parse(
      entries.fetch("deletes/metadata/#{@delete_envelope.envelope_ceterms_ctid.downcase}.json")
    )

    expect(graph_delete_payload).to eq(json_normalize(@deleted_graph_payload))
    expect(resource_delete_payload).to eq(json_normalize(@deleted_resource_payload))
    expect(metadata_delete_payload).to eq(json_normalize(@deleted_metadata_payload))
  end

  it 'writes ISO 8601 timestamps in actual upsert and delete metadata JSON entries' do
    service.call
    entries = zip_entries(uploaded_objects.values.first.fetch(:body))
    pattern = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/

    %w[upserts deletes].zip([@upload_envelope, @delete_envelope]).each do |action, envelope|
      payload = JSON.parse(entries.fetch("#{action}/metadata/#{envelope.envelope_ceterms_ctid.downcase}.json"))
      expect(payload.fetch('updated_at')).to eq(envelope.updated_at.utc.iso8601)
      expect(payload.fetch('last_verified_on')).to match(/\A\d{4}-\d{2}-\d{2}\z/)
      headers = payload.fetch('node_headers')
      %w[created_at updated_at].each { |key| expect(headers.fetch(key)).to match(pattern) }
      expect(headers.fetch('deleted_at')).to be_nil.or match(pattern)
      headers.fetch('revision_history').each do |version|
        expect(version.fetch('created_at')).to match(pattern)
      end
    end
  end

  it 'marks both version and resource cutoffs synced after upload' do
    service.call

    expect(sync.reload.last_synced_version_id).to eq(cutoff_version_id)
    expect(sync.last_synced_resource_event_id).to eq(cutoff_resource_event_id)
  end

  def json_normalize(value)
    JSON.parse(JSON.generate(value))
  end

  def zip_entries(body)
    Zip::File.open_buffer(body).each_with_object({}) do |entry, entries|
      entries[entry.name] = entry.get_input_stream.read
    end
  end
end
