require 'metadata_timestamp'

RSpec.describe MetadataTimestamp do
  it 'normalizes legacy timestamp strings and timezone offsets' do
    expect(described_class.format('2025-01-02 03:04:05 +0200')).to eq('2025-01-02T01:04:05Z')
  end

  it 'serializes native timestamps at whole-second precision' do
    expect(described_class.format(Time.iso8601('2025-01-02T03:04:05.123456Z'))).to eq('2025-01-02T03:04:05Z')
  end

  it 'preserves missing timestamps as nil' do
    expect(described_class.format(nil)).to be_nil
    expect(described_class.format('')).to be_nil
  end
end
