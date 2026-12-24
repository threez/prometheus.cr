require "../spec_helper"

describe Prometheus::Names do
  it "validates metric names" do
    Prometheus::Names.valid_metric_name?("http_requests:rate5m").should be_true
    Prometheus::Names.valid_metric_name?("_x").should be_true
    Prometheus::Names.valid_metric_name?("1abc").should be_false
    Prometheus::Names.valid_metric_name?("a-b").should be_false
    Prometheus::Names.valid_metric_name?("").should be_false
    Prometheus::Names.valid_metric_name?("ok\nbad").should be_false
  end

  it "validates label names and rejects reserved ones" do
    Prometheus::Names.valid_label_name?("code").should be_true
    Prometheus::Names.valid_label_name?("a:b").should be_false
    Prometheus::Names.valid_label_name?("__name__").should be_false
    Prometheus::Names.valid_label_name?("0a").should be_false
  end

  it "raises on invalid names" do
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Names.validate_metric_name!("a b") }
    expect_raises(Prometheus::InvalidNameError) { Prometheus::Names.validate_label_name!("__x") }
    Prometheus::Names.validate_metric_name!("ok").should eq "ok"
    Prometheus::Names.validate_label_name!("ok").should eq "ok"
  end

  it "escapes help text" do
    String.build { |io| Prometheus::Names.write_help(io, "a\\b\nc \"q\"") }.should eq "a\\\\b\\nc \"q\""
  end

  it "escapes label values" do
    String.build { |io| Prometheus::Names.write_label_value(io, "a\\b\nc \"q\"") }.should eq "a\\\\b\\nc \\\"q\\\""
  end

  it "formats values" do
    Prometheus::Names.format_value(1.0).should eq "1"
    Prometheus::Names.format_value(-0.0).should eq "0"
    Prometheus::Names.format_value(2.5).should eq "2.5"
    Prometheus::Names.format_value(Float64::INFINITY).should eq "+Inf"
    Prometheus::Names.format_value(-Float64::INFINITY).should eq "-Inf"
    Prometheus::Names.format_value(Float64::NAN).should eq "NaN"
    Prometheus::Names.format_value(1e20).to_f64.should eq 1e20
    Prometheus::Names.format_value(0.1 + 0.2).to_f64.should eq 0.1 + 0.2
  end
end
