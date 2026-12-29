require 'spec_helper'
require 'cloud_controller/blobstore/url_generator/local_url_generator'

module CloudController
  module Blobstore
    RSpec.describe LocalUrlGenerator do
      let(:blobstore_host) { 'api.example.com' }
      let(:tls_port) { 9293 }
      let(:connection_options) do
        {
          blobstore_host: blobstore_host,
          blobstore_tls_port: tls_port,
          user: username,
          password: password
        }
      end

      let(:username) { 'username' }
      let(:password) { 'password' }

      let(:package_blobstore) { instance_double(Blobstore::Client, exists?: true) }
      let(:buildpack_cache_blobstore) { instance_double(Blobstore::Client, exists?: true) }
      let(:admin_buildpack_blobstore) { instance_double(Blobstore::Client, exists?: true) }
      let(:droplet_blobstore) { instance_double(Blobstore::Client, exists?: true) }

      subject(:url_generator) do
        LocalUrlGenerator.new(connection_options,
                              package_blobstore,
                              buildpack_cache_blobstore,
                              admin_buildpack_blobstore,
                              droplet_blobstore)
      end

      describe 'admin buildpacks' do
        let(:buildpack) { create(:buildpack) }

        it 'gives an HTTPS URI to the blobstore host/port' do
          uri = URI.parse(url_generator.admin_buildpack_download_url(buildpack))
          expect(uri.scheme).to eql 'https'
          expect(uri.host).to eql blobstore_host
          expect(uri.port).to eql tls_port
          expect(uri.user).to eql 'username'
          expect(uri.password).to eql 'password'
          expect(uri.path).to eql "/staging/buildpacks/#{buildpack.guid}/download"
        end

        context 'and the package does not exist' do
          before { allow(admin_buildpack_blobstore).to receive_messages(exists?: false) }

          it 'returns nil' do
            expect(url_generator.admin_buildpack_download_url(buildpack)).to be_nil
          end
        end
      end

      describe 'download app buildpack cache' do
        let(:app_model) { double(:app_model, guid: Sham.guid) }
        let(:stack) { Sham.name }

        it 'gives an HTTPS URI to the blobstore host/port' do
          uri = URI.parse(url_generator.buildpack_cache_download_url(app_model.guid, stack))
          expect(uri.scheme).to eql 'https'
          expect(uri.host).to eql blobstore_host
          expect(uri.port).to eql tls_port
          expect(uri.user).to eql 'username'
          expect(uri.password).to eql 'password'
          expect(uri.path).to eql "/staging/v3/buildpack_cache/#{stack}/#{app_model.guid}/download"
        end

        context 'and the app does not exist in the blobstore' do
          before { allow(buildpack_cache_blobstore).to receive_messages(exists?: false) }

          it 'returns nil' do
            expect(url_generator.buildpack_cache_download_url(app_model.guid, stack)).to be_nil
          end
        end
      end

      describe 'droplet downloads' do
        let(:droplet) { create(:droplet_model) }

        it 'returns an HTTPS url to cloud controller' do
          uri = URI.parse(url_generator.droplet_download_url(droplet))
          expect(uri.scheme).to eql 'https'
          expect(uri.host).to eql blobstore_host
          expect(uri.port).to eql tls_port
          expect(uri.user).to eql 'username'
          expect(uri.password).to eql 'password'
          expect(uri.path).to eql "/staging/v3/droplets/#{droplet.guid}/download"
        end

        it 'returns nil when no droplet is requested' do
          uri = url_generator.droplet_download_url(nil)
          expect(uri).to be_nil
        end

        context 'when the droplet does not exist in the blobstore' do
          before { allow(droplet_blobstore).to receive_messages(exists?: false) }

          it 'returns nil' do
            expect(url_generator.droplet_download_url(droplet)).to be_nil
          end
        end
      end

      describe 'package' do
        let(:package) { create(:package_model) }

        it 'gives an HTTPS URI to the blobstore host/port' do
          uri = URI.parse(url_generator.package_download_url(package))
          expect(uri.scheme).to eql 'https'
          expect(uri.host).to eql blobstore_host
          expect(uri.port).to eql tls_port
          expect(uri.user).to eql 'username'
          expect(uri.password).to eql 'password'
          expect(uri.path).to eql "/staging/packages/#{package.guid}"
        end

        context 'and the package does not exist' do
          before { allow(package_blobstore).to receive_messages(exists?: false) }

          it 'returns nil' do
            expect(url_generator.package_download_url(package)).to be_nil
          end
        end
      end
    end
  end
end
