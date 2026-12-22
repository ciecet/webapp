#!/usr/bin/env ruby
# FolderSettings: what is on, and what its files hold.
#
#   tools/test ruby test/foldersettings_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require_relative '../foldersettings'

class FolderSettingsTest < Minitest::Test
    USER = "a@example.com"
    FILES = {"." => %w(top.jpg), "trip" => %w(trip/one.jpg trip/two.jpg),
            "trip/day" => %w(trip/day/three.jpg)}

    def setup
        @root = Dir.mktmpdir("foldersettings-test-")
        FileUtils.mkdir_p File.join(@root, "trip/day")
        @settings = FolderSettings.new(@root, "test", default: true)
    end

    def teardown
        FileUtils.rm_rf @root
    end

    def file folder, account = USER
        File.join(@root, folder, ".webapp/test", account)
    end

    def saved folder
        JSON.parse(File.read(file(folder)))
    end

    # What is on, which both ways to ask agree about
    def on account = USER
        selected = FILES.flat_map { |folder, files|
            @settings.select(account, folder, files)
        }
        one_by_one = FILES.values.flatten.select { |path|
            @settings.file_on?(account, path)
        }
        assert_equal one_by_one, selected
        selected
    end

    def test_all_is_as_default_says_without_settings
        assert_equal FILES.values.flatten, on
        @settings = FolderSettings.new(@root, "test", default: false)
        assert_empty on
    end

    def test_the_nearest_setting_counts
        @settings.set USER, ".", ".", false
        @settings.set USER, "trip", ".", true
        @settings.set USER, "trip/day", ".", false
        @settings.set USER, "trip", "two.jpg", false
        assert_equal %w(trip/one.jpg), on
        @settings.set USER, "trip/day", "three.jpg", true
        assert_equal %w(trip/one.jpg trip/day/three.jpg), on
    end

    def test_accounts_have_their_own_settings
        @settings.set USER, ".", ".", false
        assert_empty on
        assert_equal FILES.values.flatten, on("b@example.com")
        assert_equal FILES.values.flatten, on(nil)
    end

    def test_settings_are_kept_in_the_folder_they_are_about
        @settings.set USER, "trip", ".", false
        @settings.set USER, "trip", "one.jpg", true
        @settings.set USER, ".", "top.jpg", false
        assert_equal({"." => false, "one.jpg" => true}, saved("trip"))
        assert_equal({"top.jpg" => false}, saved("."))
    end

    def test_a_setting_as_the_folder_above_outlasts_a_change_there
        @settings.set USER, ".", ".", false
        @settings.set USER, "trip", ".", false
        @settings.set USER, ".", ".", true
        assert_equal %w(top.jpg), on
    end

    def test_a_dropped_setting_follows_the_folder_above_again
        @settings.set USER, "trip", ".", false
        assert_equal false, @settings.own(USER, "trip")
        @settings.set USER, "trip", ".", nil
        assert_nil @settings.own(USER, "trip")
        refute File.exist?(file("trip"))
        assert_equal FILES.values.flatten, on
    end

    def test_settings_go_along_with_a_renamed_folder
        @settings.set USER, "trip", ".", false
        File.rename File.join(@root, "trip"), File.join(@root, "journey")
        refute @settings.folder_on?(USER, "journey")
        assert @settings.folder_on?(USER, "trip")
    end

    def test_a_broken_file_or_value_counts_as_none
        FileUtils.mkdir_p File.dirname(file("trip"))
        ["{", "[]"].each { |text|
            File.write file("trip"), text
            assert_output(nil, /ignoring .*trip/) { on }
        }
        File.write file("trip"), '{".": "no", "one.jpg": false}'
        assert_equal FILES.values.flatten - %w(trip/one.jpg), on
    end

    def test_an_account_cannot_name_a_file_elsewhere
        @settings.set USER, ".", ".", false
        assert_empty on
        assert_equal FILES.values.flatten, on("x/../#{USER}")
    end
end
