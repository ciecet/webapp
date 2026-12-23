#!/usr/bin/env ruby
# Access: who may read what; and tools/convert-access, which made its
# settings from the marks used before.
#
#   tools/test ruby test/access_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'
require_relative '../access'
require_relative '../foldertree'

class AccessTest < Minitest::Test
    USER = "a@example.com"
    ADMIN = "admin@example.com"
    FILES = %w(top.txt open/a.txt open/b.txt open/in/c.txt some/a.txt
            some/b.txt shut/a.txt)

    def setup
        @dir = Dir.mktmpdir("access-test-")
        @root = File.join(@dir, "media")
        FILES.each { |file|
            FileUtils.mkdir_p File.dirname(path(file))
            File.write path(file), file
        }
        @tree = FolderTree.new(@root)
        @access = Access.new(@tree, admins: [ADMIN])
    end

    def teardown
        @tree.close
        FileUtils.rm_rf @dir
    end

    def path file
        File.join(@root, file)
    end

    # Files the user may read, which both ways to ask agree about
    def readable user, access = @access
        one_by_one = FILES.select { |f| access.readable?(user, path(f)) }
        selected = FILES.group_by { |f| File.dirname(f) }.flat_map { |d, files|
            access.select(user, path(d), files)
        }
        assert_equal one_by_one.sort, selected.sort
        one_by_one
    end

    def test_nothing_is_readable_but_for_admins
        assert_empty readable(USER)
        assert_empty readable(nil)
        assert_equal FILES, readable(ADMIN)
        assert_equal FILES, readable(nil, Access.new(@tree))
    end

    def test_a_folder_goes_for_all_below_it
        @access.set USER, path("open"), true
        @access.set USER, path("open/b.txt"), false
        assert_equal %w(open/a.txt open/in/c.txt), readable(USER)
        File.write path("open/new.txt"), ""
        assert @access.readable?(USER, path("open/new.txt"))
    end

    def test_anyone_adds_to_what_an_account_may_read
        @access.set "anyone", path("open/a.txt"), true
        @access.set USER, path("top.txt"), true
        @access.set USER, path("open"), false
        assert_equal %w(open/a.txt), readable(nil)
        assert_equal %w(top.txt open/a.txt), readable(USER)
    end

    def test_folders_on_the_way_are_visible_but_not_readable
        @access.set USER, path("open/in/c.txt"), true
        assert @access.visible?(USER, path("open"))
        assert @access.visible?(USER, path("open/in"))
        refute @access.readable?(USER, path("open"))
        refute @access.visible?(USER, path("open/a.txt"))
        refute @access.visible?(USER, path("shut"))
        refute @access.visible?(nil, path("open"))
    end

    def test_a_folder_served_alone_has_what_is_on_above_it
        open = Access.new(@tree.below("open"), admins: [ADMIN])
        refute open.readable?(USER, path("open/a.txt"))
        @access.set USER, @root, true
        assert open.readable?(USER, path("open/a.txt"))
        assert open.readable?(USER, path("open"))
        @access.set USER, path("open/in"), false
        refute open.readable?(USER, path("open/in/c.txt"))
        assert_raises(ArgumentError) { open.readable?(USER, path("top.txt")) }
    end

    def test_lists_where_an_account_has_settings
        assert_empty @access.settings(USER)
        @access.set USER, path("some/b.txt"), true
        @access.set USER, path("open"), true
        @access.set USER, path("open/in"), false
        @access.set USER, path("top.txt"), true
        @access.set USER, @root, false
        @access.set "anyone", path("shut"), true
        assert_equal [[@root, false], [path("open"), true],
                [path("open/in"), false], [path("some/b.txt"), true],
                [path("top.txt"), true]], @access.settings(USER)
        @access.set USER, path("open/in"), nil
        File.delete path("top.txt")
        @tree.reread "."
        assert_equal [@root, path("open"), path("some/b.txt")],
                @access.settings(USER).map(&:first)
    end

    def test_paths_elsewhere_are_refused
        assert_raises(ArgumentError) { @access.readable?(USER, @dir) }
        assert_raises(ArgumentError) { @access.readable?(USER, "#{@root}2") }
    end

    def mark account, *names
        names.each { |name|
            dir = File.join(File.dirname(path(name)), ".webapp/access", account)
            FileUtils.mkdir_p dir
            FileUtils.touch File.join(dir, File.basename(name))
        }
    end

    def convert *args
        Open3.capture2e(File.join(__dir__, "../tools/convert-access"), @root,
                *args)
    end

    def test_marks_become_settings_with_the_same_files
        mark USER, "open", "open/a.txt", "open/b.txt", "some", "some/b.txt",
                "gone.txt"
        mark "anyone", "top.txt"
        backup = File.join(@dir, "marks.tgz")

        (out, status) = convert
        assert status.success?, out
        assert_empty readable(USER)

        (out, status) = convert(backup)
        assert status.success?, out
        FILES.each { |file| @tree.reread File.dirname(file) }
        assert_equal %w(top.txt open/a.txt open/b.txt some/b.txt),
                readable(USER)
        assert_equal %w(top.txt), readable(nil)
        assert_equal true, @access.own(USER, path("open"))
        assert_equal false, @access.own(USER, path("open/in"))

        # and back
        Dir.glob("**/.webapp/access/*", base: @root) { |f| File.delete path(f) }
        assert system("tar", "xzf", backup, "-C", @root)
        assert File.empty?(path("some/.webapp/access/#{USER}/b.txt"))
    end

    def test_what_are_no_marks_stops_the_conversion
        mark USER, "open/a.txt"
        File.write path("open/.webapp/access/#{USER}/a.txt"), "not empty"
        (out, status) = convert(File.join(@dir, "marks.tgz"))
        refute status.success?
        assert_match(/not a folder of marks/, out)
        assert File.exist?(path("open/.webapp/access/#{USER}/a.txt"))
    end
end
