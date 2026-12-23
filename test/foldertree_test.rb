#!/usr/bin/env ruby
# FolderTree: that its memory is as the disk, whatever happens there.
#
#   tools/test ruby test/foldertree_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../foldertree'

class FolderTreeTest < Minitest::Test
    KIM = ".webapp/access/kim@example.com"

    def setup
        @dir = Dir.mktmpdir("foldertree-test-")
        @root = File.join(@dir, "media")
        %w(top.txt trip/a.jpg trip/b.jpg trip/day/c.jpg other/d.jpg
                trip/.webapp/thumb/a.jpg).each { |rel| put rel }
        put "trip/day/#{KIM}", "day"
        @tree = FolderTree.new(@root)
    end

    def teardown
        @tree.close
        FileUtils.rm_rf @dir
    end

    def full rel
        File.join(@root, rel)
    end

    def put rel, text = rel
        FileUtils.mkdir_p File.dirname(full(rel))
        File.write full(rel), text
    end

    def move from, to
        File.rename full(from), full(to)
    end

    # What the tree comes to know by itself, within a few seconds
    def assert_soon expected
        deadline = Time.now + 10
        sleep 0.02 until (now = yield) == expected || Time.now > deadline
        assert expected == now, "#{now.inspect} instead of #{expected.inspect}"
    end

    # As a tree that reads the disk only now has it
    def on_disk
        fresh = FolderTree.new(@root)
        state fresh
    ensure
        fresh.close
    end

    def state tree
        [tree.files, tree.records("access")]
    end

    # Each folder is watched once, and none that is gone
    def assert_watches_fit
        watched = File.read("/proc/self/fdinfo/#{
            @tree.instance_variable_get(:@inotify).
                    instance_variable_get(:@io).fileno}").scan(/^inotify/).size
        known = @tree.instance_variable_get(:@folders).values.
                flat_map(&:watches).uniq.size
        assert_equal known, watched
    end

    def test_has_all_files_and_records
        assert_equal({"." => %w(top.txt), "other" => %w(d.jpg),
            "trip" => %w(a.jpg b.jpg), "trip/day" => %w(c.jpg)}, @tree.files)
        assert_equal({"trip/day" => {"kim@example.com" => "day"}},
                @tree.records("access"))
        assert_empty @tree.records("thumb")
        assert_empty @tree.records("none")
        assert_empty @tree.above
    end

    def test_new_and_deleted_files_and_folders
        put "trip/new.jpg"
        put "far/in/new.jpg"
        File.delete full("trip/a.jpg")
        FileUtils.rm_r full("other")
        assert_soon({"." => %w(top.txt), "far" => [], "far/in" => %w(new.jpg),
            "trip" => %w(b.jpg new.jpg), "trip/day" => %w(c.jpg)}) {
            @tree.files
        }
        put "far/in/later.jpg"
        assert_soon(%w(later.jpg new.jpg)) { @tree.files["far/in"] }
        assert_watches_fit
    end

    def test_leaves_out_names_that_are_not_utf8
        assert_equal %w(a.jpg b.jpg), @tree.files["trip"]
        put "trip/\xb0\xa1.jpg"
        put "trip/\xb0\xa1/in.jpg"
        (_, err) = capture_io { @tree.reread "trip" }
        assert_equal %w(a.jpg b.jpg), @tree.files["trip"]
        assert_equal %w(. other trip trip/day), @tree.files.keys.sort
        assert_includes err, '"\xB0\xA1.jpg"'
        assert_watches_fit
    end

    def test_a_moved_folder_takes_all_below_it_along
        move "trip", "other/trip"
        moved = {"other/trip/day" => {"kim@example.com" => "day"}}
        assert_soon(moved) { @tree.records("access") }
        assert_equal %w(. other other/trip other/trip/day),
                @tree.files.keys.sort

        # and is still told about, in its new place
        put "other/trip/day/e.jpg"
        assert_soon(%w(c.jpg e.jpg)) { @tree.files["other/trip/day"] }
        FileUtils.rm_r full("other/trip/day/.webapp")
        assert_soon({}) { @tree.records("access") }
        assert_watches_fit
    end

    def test_a_folder_moved_out_is_told_about_no_more
        File.rename full("trip"), File.join(@dir, "trip")
        assert_soon(%w(. other)) { @tree.files.keys.sort }
        assert_watches_fit
        File.rename File.join(@dir, "trip"), full("back")
        assert_soon(%w(. back back/day other)) { @tree.files.keys.sort }
        assert_watches_fit
    end

    def test_another_folder_by_the_same_name
        FileUtils.rm_r full("trip")
        put "trip/other/x.jpg"
        assert_soon(%w(. other trip trip/other)) { @tree.files.keys.sort }
        put "trip/y.jpg"
        assert_soon(%w(y.jpg)) { @tree.files["trip"] }

        # two that change places
        move "trip", "between"
        move "other", "trip"
        move "between", "other"
        assert_soon([%w(d.jpg), %w(y.jpg)]) {
            @tree.files.values_at("trip", "other")
        }
        put "other/other/z.jpg"
        assert_soon(%w(x.jpg z.jpg)) { @tree.files["other/other"] }
        assert_watches_fit
    end

    def test_records_written_by_hand
        put "other/#{KIM}", "first"
        put "trip/day/#{KIM}", "changed"
        texts = ->(folder) {
            @tree.records("access").dig(folder, "kim@example.com")
        }
        assert_soon(%w(first changed)) { %w(other trip/day).map(&texts) }
        File.write full("other/#{KIM}"), "second"
        assert_soon("second") { texts.("other") }
        File.delete full("other/#{KIM}")
        assert_soon(nil) { texts.("other") }
    end

    def test_reread_does_not_wait_to_be_told
        put "trip/new.jpg"
        put "trip/#{KIM}", "new"
        @tree.reread "trip"
        assert_includes @tree.files["trip"], "new.jpg"
        assert_equal "new", @tree.records("access")["trip"]["kim@example.com"]
        put "a/b/c.jpg"
        @tree.reread "a/b"
        assert_equal %w(c.jpg), @tree.files["a/b"]
        FileUtils.rm_r full("a")
        @tree.reread "a/b"
        assert_nil @tree.files["a/b"]
    end

    def test_an_answer_stays_as_it_was
        (files, records) = before = state(@tree)
        copy = Marshal.load(Marshal.dump(before))
        put "trip/new.jpg"
        put "trip/#{KIM}"
        @tree.reread "trip"
        assert_equal copy, [files, records]
        refute_equal copy, state(@tree)
    end

    def test_links_to_folders_are_followed_once
        elsewhere = File.join(@dir, "elsewhere")
        FileUtils.mkdir_p File.join(elsewhere, "in")
        File.symlink @root, File.join(elsewhere, "in/circle")
        File.symlink elsewhere, full("trip/link")
        assert_soon([]) { @tree.files["trip/link/in"] }
        refute @tree.files.key?("trip/link/in/circle")
        File.write File.join(elsewhere, "in/new.jpg"), ""
        assert_soon(%w(new.jpg)) { @tree.files["trip/link/in"] }

        # a folder known by two paths is told about for both
        File.symlink full("other"), full("again")
        assert_soon(%w(d.jpg)) { @tree.files["again"] }
        put "other/e.jpg"
        assert_soon([%w(d.jpg e.jpg)] * 2) {
            @tree.files.values_at("again", "other")
        }
        File.delete full("again")
        assert_soon(false) { @tree.files.key?("again") }
        put "other/f.jpg"
        assert_soon(%w(d.jpg e.jpg f.jpg)) { @tree.files["other"] }
        assert_watches_fit
    end

    def test_a_part_calls_folders_by_its_own_paths
        put KIM, "top"
        put "other/#{KIM}", "other"
        @tree.reread "."
        trip = @tree.below("trip")
        assert_equal full("trip"), trip.root
        assert_equal({"." => %w(a.jpg b.jpg), "day" => %w(c.jpg)}, trip.files)
        assert_equal({"day" => "day", @root => "top"},
                trip.records("access").transform_values { |r| r.values[0] })
        assert_equal [@root], trip.above
        assert_equal [full("trip"), @root], @tree.below("trip/day").above
        assert_same trip.files, trip.files
        put "trip/day/e.jpg"
        trip.reread "day"
        assert_equal %w(c.jpg e.jpg), trip.files["day"]
    end

    # While nothing is read, more changes come than the kernel keeps
    def test_reads_all_again_when_changes_were_lost
        limit = Integer(File.read("/proc/sys/fs/inotify/max_queued_events"))
        @tree.files
        lost = false
        @tree.define_singleton_method(:start_over) { lost = true; super() }
        @tree.instance_variable_get(:@lock).synchronize {
            (limit / 2 + 1).times {
                File.write full("other/x"), ""
                File.delete full("other/x")
            }
            put "far/new.jpg"
            move "trip/day", "day"
        }
        assert_soon(on_disk) { state(@tree) }
        assert lost
        assert_equal %w(new.jpg), @tree.files["far"]
        assert_watches_fit
    end

    # Anything at any time; at the end memory and disk are the same
    def test_ends_up_as_the_disk_after_many_changes
        random = Random.new(Minitest.seed)
        folders = -> {
            Dir.glob("**/*/", base: @root).map { |f| f.chomp("/") }
        }
        @tree.files
        600.times { |i|
            sleep 0.05 if i % 40 == 0
            folder = folders.().sample(random:) || "."
            case random.rand(10)
            when 0..2 then put "#{folder}/#{random.rand(5)}/#{i}.jpg"
            when 3..4 then put "#{folder}/f#{random.rand(5)}.jpg"
            when 5 then put "#{folder}/#{KIM}", i.to_s
            when 6 then FileUtils.rm_rf full("#{folder}/.webapp")
            when 7
                next if folders.().count { |f| "#{f}/".start_with?(folder) } > 3
                FileUtils.rm_rf full(folder)
            else
                to = File.join(folders.().sample(random:) || ".",
                        random.rand(5).to_s)
                next if folder == "." || "#{to}/".start_with?("#{folder}/") ||
                        File.exist?(full(to))
                move folder, to
            end
        }
        assert_operator folders.().size, :>, 5
        assert_soon(on_disk) { state(@tree) }
        assert_watches_fit
    end
end
