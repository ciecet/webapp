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
        @tree = FolderTree.new(@root)
        @settings = FolderSettings.new(@tree, "test", default: true)
    end

    def teardown
        @tree.close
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
        @settings = FolderSettings.new(@tree, "test", default: false)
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

    def test_the_root_follows_the_folders_above_it
        @settings.set USER, ".", ".", false
        trip = FolderSettings.new(@tree.below("trip"), "test", default: true)
        refute trip.folder_on?(USER, ".")
        refute trip.above(USER, ".")
        assert_empty trip.select(USER, "day", %w(day/three.jpg))
        assert trip.folder_on?("b@example.com", ".")
        assert_nil trip.own(USER, ".")
        trip.set USER, ".", ".", true
        refute trip.above(USER, ".")
        assert trip.file_on?(USER, "day/three.jpg")
        refute @settings.folder_on?(USER, ".")
        assert_equal [[".", ".", true]], trip.all(USER)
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

    def test_finds_what_is_on_somewhere_below
        @settings = FolderSettings.new(@tree, "test", default: false)
        refute @settings.on_below?(USER, ".")
        @settings.set USER, "trip/day", "three.jpg", true
        @settings.set "b@example.com", ".", "top.jpg", true
        [@settings, FolderSettings.new(@tree, "test", default: false)].
                each { |settings|
            assert settings.on_below?(USER, ".")
            assert settings.on_below?(USER, "trip")
            assert settings.on_below?(USER, "trip/day")
            refute settings.on_below?(USER, "tri")
            refute settings.on_below?("b@example.com", "trip")
            assert_equal [USER, "b@example.com"], settings.accounts
        }
        @settings.set USER, "trip/day", "three.jpg", false
        refute @settings.on_below?(USER, ".")
        @settings.set USER, "trip/day", "three.jpg", nil
        assert_equal ["b@example.com"], @settings.accounts
    end

    def test_finds_settings_below_a_link_to_a_folder
        elsewhere = Dir.mktmpdir("foldersettings-test-")
        FileUtils.mkdir_p File.join(elsewhere, "in")
        File.symlink elsewhere, File.join(@root, "trip/link")
        File.symlink @root, File.join(elsewhere, "in/circle")
        @settings.set USER, "trip/link/in", ".", true
        assert FolderSettings.new(@tree, "test", default: false).
                on_below?(USER, "trip")
    ensure
        FileUtils.rm_rf elsewhere
    end

    def test_settings_go_along_with_a_renamed_folder
        @settings.set USER, "trip", ".", false
        File.rename File.join(@root, "trip"), File.join(@root, "journey")
        refute @settings.folder_on?(USER, "journey")
        assert @settings.folder_on?(USER, "trip")
        @tree.reread "."
        assert_equal [["journey", ".", false]], @settings.all(USER)
    end

    # One is asked before something is handed out, the other shows it
    def test_what_is_changed_by_hand_holds_before_the_tree_has_it
        @settings.set USER, "trip", ".", true
        File.write file("trip"), '{".": false}'
        refute @settings.folder_on?(USER, "trip")
        refute @settings.file_on?(USER, "trip/one.jpg")
        @tree.reread "trip"
        assert_equal false, @settings.own(USER, "trip")
    end

    def test_a_broken_file_or_value_counts_as_none
        FileUtils.mkdir_p File.dirname(file("trip"))
        ["{", "[]"].each { |text|
            File.write file("trip"), text
            @tree.reread "trip"
            assert_output(nil, /ignoring .*trip/) { on }
        }
        File.write file("trip"), '{".": "no", "one.jpg": false}'
        @tree.reread "trip"
        assert_equal FILES.values.flatten - %w(trip/one.jpg), on
    end

    def test_an_account_cannot_name_a_file_elsewhere
        @settings.set USER, ".", ".", false
        assert_empty on
        assert_equal FILES.values.flatten, on("x/../#{USER}")
    end
end
