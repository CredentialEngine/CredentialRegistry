require 'metadata_timestamp'

RSpec.describe MetadataTimestamp do
  it 'normalizes legacy timestamp strings and timezone offsets' do
    expect(described_class.format('2025-01-02 03:04:05 +0200')).to eq('2025-01-02T01:04:05Z')
  end

  it 'serializes native timestamps at whole-second precision' do
    expect(described_class.format(Time.iso8601('2025-01-02T03:04:05.123456Z'))).to eq('2025-01-02T03:04:05Z')
  end

  it 'normalizes dates to midnight in the configured time zone' do
    Time.use_zone('Pacific Time (US & Canada)') do
      expect(described_class.format(Date.new(2020, 2, 29))).to eq('2020-02-29T08:00:00Z')
    end
  end

  it 'preserves the instant represented by a DateTime' do
    expect(described_class.format(DateTime.iso8601('2025-01-02T03:04:05+02:00'))).to eq('2025-01-02T01:04:05Z')
  end

  it 'preserves missing timestamps as nil' do
    expect(described_class.format(nil)).to be_nil
    expect(described_class.format('')).to be_nil
  end
end
