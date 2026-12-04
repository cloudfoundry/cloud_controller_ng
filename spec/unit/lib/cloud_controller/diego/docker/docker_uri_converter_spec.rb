require 'spec_helper'
require 'cloud_controller/diego/docker/docker_uri_converter'
require 'utils/uri_utils'

module VCAP::CloudController
  RSpec.describe DockerURIConverter do
    let(:converter) { DockerURIConverter.new }

    context('and the docker image url has no host') do
      context('and image only') do
        let(:image_url) { 'image' }

        it 'prefix the path "docker" host and with "library/"' do
          expect(converter.convert(image_url)).to eq('docker:///library/image')
        end
      end

      context('and user/image') do
        let(:image_url) { 'user/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker:///user/image')
        end
      end

      context('and a image with tag') do
        let(:image_url) { 'image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker:///library/image#tag')
        end
      end

      context('and a user/image with tag') do
        let(:image_url) { 'user/image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker:///user/image#tag')
        end
      end

      context('and a user/image@sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08') do
        let(:image_url) { 'user/image@sha256:9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker:///user/image@sha256#9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08')
        end
      end
    end

    context('and the docker image url has host:port') do
      context('and image only') do
        let(:image_url) { '10.244.2.6:8080/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://10.244.2.6:8080/image')
        end
      end

      context('and a host with port (without a tld)') do
        let(:image_url) { 'foobar:8080/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://foobar:8080/image')
        end
      end

      context('and the host is localhost') do
        let(:image_url) { 'localhost/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://localhost/image')
        end
      end

      context('and the host is an IPv6 literal with a port') do
        let(:image_url) { '[::1]:5000/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://[::1]:5000/image')
        end
      end

      context('and the port is zero') do
        let(:image_url) { 'example.com:0/image' }

        it 'drops the port' do
          expect(converter.convert(image_url)).to eq('docker://example.com/image')
        end
      end

      context('and the port has leading zeros') do
        let(:image_url) { 'example.com:05000/image' }

        it 'normalizes the port' do
          expect(converter.convert(image_url)).to eq('docker://example.com:5000/image')
        end
      end

      context('and the port is not numeric') do
        let(:image_url) { 'example.com:abc/image' }

        it 'raises an InvalidURIError' do
          expect { converter.convert(image_url) }.to raise_error(Addressable::URI::InvalidURIError, /Invalid port number/)
        end
      end

      context('and the port is empty') do
        let(:image_url) { 'example.com:/image' }

        it 'raises an InvalidURIError' do
          expect { converter.convert(image_url) }.to raise_error(Addressable::URI::InvalidURIError, /Invalid port number/)
        end
      end

      context('and the registry contains userinfo') do
        let(:image_url) { 'user:pass@example.com/image' }

        it 'keeps the userinfo in the rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://user:pass@example.com/image')
        end
      end

      context('and user/image') do
        let(:image_url) { '10.244.2.6:8080/user/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://10.244.2.6:8080/user/image')
        end
      end

      context('and a image with tag') do
        let(:image_url) { '10.244.2.6:8080/image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://10.244.2.6:8080/image#tag')
        end
      end

      context('and a user/image with tag') do
        let(:image_url) { '10.244.2.6:8080/user/image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://10.244.2.6:8080/user/image#tag')
        end
      end
    end

    context('and the docker image url has host docker.io') do
      context('and image only') do
        let(:image_url) { 'docker.io/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://docker.io/library/image')
        end
      end

      context('and user/image') do
        let(:image_url) { 'docker.io/user/image' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://docker.io/user/image')
        end
      end

      context('and image with tag') do
        let(:image_url) { 'docker.io/image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://docker.io/library/image#tag')
        end
      end

      context('and a user/image with tag') do
        let(:image_url) { 'docker.io/user/image:tag' }

        it 'builds the correct rootFS path' do
          expect(converter.convert(image_url)).to eq('docker://docker.io/user/image#tag')
        end
      end
    end

    context('and the docker image url has scheme') do
      let(:image_url) { 'https://docker.io/repo' }

      it('errors') do
        expect do
          converter.convert image_url
        end.to raise_error(UriUtils::InvalidDockerURI, 'Docker URI [https://docker.io/repo] should not contain scheme')
      end
    end
  end
end
