extends GutTest

var _snapshot: Dictionary


func before_each():
	_snapshot = GUTCheckCollector.snapshot()
	GUTCheckCollector.unlock()
	GUTCheckCollector.clear()


func after_each():
	GUTCheckCollector.restore_snapshot(_snapshot)


func test_empty_coverage_produces_valid_xml():
	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()
	assert_string_contains(xml, '<?xml version="1.0" ?>')
	assert_string_contains(xml, '<coverage ')
	assert_string_contains(xml, '</coverage>')


func test_basic_cobertura_output():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/player.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/player.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 1 hit
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'filename="src/player.gd"')
	assert_string_contains(xml, '<line number="1" hits="1"')
	assert_string_contains(xml, '<line number="2" hits="0"')
	assert_string_contains(xml, 'line-rate=')
	assert_string_contains(xml, '<packages>')
	assert_string_contains(xml, '</packages>')


func test_function_records_in_cobertura():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://test.gd"

	var func_info = GUTCheckFunctionInfo.new("my_func", 5)
	func_info.end_line = 10
	script_map.functions.append(func_info)

	script_map.lines[5] = GUTCheckLineInfo.new(
		5, GUTCheckScriptMap.LineType.FUNC_DEF, "my_func")
	script_map.lines[6] = GUTCheckLineInfo.new(
		6, GUTCheckScriptMap.LineType.EXECUTABLE, "my_func")
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://test.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<method name="my_func"')
	assert_string_contains(xml, '<methods>')


func test_branch_coverage_in_cobertura():
	var instrumenter = GUTCheckInstrumenter.new()
	var source = "func foo(x):\n\tif x > 5:\n\t\treturn true\n\telse:\n\t\treturn false"
	var result = instrumenter.instrument(source, 0, "res://branch_test.gd")

	GUTCheckCollector.register_script(0, "res://branch_test.gd", result.probe_count, result.script_map)
	GUTCheckCollector.enable()
	# Fire all probes
	for pid in range(result.probe_count):
		GUTCheckCollector.hit(0, pid)
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'branch="true"')
	assert_string_contains(xml, 'condition-coverage=')
	assert_string_contains(xml, 'branch-rate=')


func test_xml_escaping():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = 'res://src/my&script.gd'
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, 'res://src/my&script.gd', script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, "my&amp;script")
	assert_false(xml.contains('my&script'), "Ampersand should be escaped")


func test_export_cobertura_writes_file_to_disk():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/disk_test.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/disk_test.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var tmp_path := "user://test_cobertura_output.xml"
	var result := exporter.export_cobertura(tmp_path)
	assert_eq(result, OK, "export_cobertura should return OK")

	var file := FileAccess.open(tmp_path, FileAccess.READ)
	assert_not_null(file, "Output file should exist")
	if file:
		var content := file.get_as_text()
		file.close()
		assert_string_contains(content, '<?xml version="1.0" ?>')
		assert_string_contains(content, '</coverage>')
		DirAccess.remove_absolute(tmp_path)


func test_export_cobertura_with_bad_path_returns_error():
	var exporter = GUTCheckCoberturaExporter.new()
	var result := exporter.export_cobertura("/nonexistent/directory/file.xml")
	assert_ne(result, OK, "Should return error for invalid path")


func test_source_root_emits_sources_element():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/source_root_test.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/source_root_test.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura("/my/project/root")

	assert_string_contains(xml, '<sources>')
	assert_string_contains(xml, '<source>/my/project/root</source>')
	assert_string_contains(xml, '</sources>')


func test_no_source_root_omits_sources_element():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/no_root_test.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/no_root_test.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_false(xml.contains('<sources>'), "No sources element without source_root")


func test_script_with_no_functions_emits_empty_methods():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/no_funcs.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/no_funcs.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<methods>')
	assert_string_contains(xml, '</methods>')
	# No <method> tags between them
	assert_false(xml.contains('<method name='), "No method elements for scripts without functions")


func test_script_with_no_branches_reports_zero_branch_rate():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/no_branches.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/no_branches.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'branch-rate="0"')
	assert_string_contains(xml, 'branches-valid="0"')
	assert_string_contains(xml, 'branches-covered="0"')


func test_function_with_inner_class_prefix():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/inner_cls.gd"

	var func_info = GUTCheckFunctionInfo.new("my_method", 10, "InnerClass")
	func_info.end_line = 15
	script_map.functions.append(func_info)

	script_map.lines[10] = GUTCheckLineInfo.new(
		10, GUTCheckScriptMap.LineType.FUNC_DEF, "my_method", "InnerClass")
	script_map.lines[11] = GUTCheckLineInfo.new(
		11, GUTCheckScriptMap.LineType.EXECUTABLE, "my_method", "InnerClass")
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/inner_cls.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<method name="InnerClass.my_method"')


func test_branch_condition_elements_emitted():
	# Build a script with an if/else via manual construction
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/branch_cond.gd"

	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.BRANCH_IF)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[3] = GUTCheckLineInfo.new(
		3, GUTCheckScriptMap.LineType.BRANCH_ELSE)
	script_map.lines[4] = GUTCheckLineInfo.new(
		4, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)
	# Probe layout: 0=line1 exec, 1=line2 exec, 2=line4 exec,
	#               3=if-true, 4=if-false, 5=else

	GUTCheckCollector.register_script(0, "res://src/branch_cond.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 1 exec (if line)
	GUTCheckCollector.hit(0, 1)  # line 2 exec (if body)
	GUTCheckCollector.hit(0, 2)  # line 4 exec (else body)
	GUTCheckCollector.hit(0, 3)  # if-true branch probe
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'branch="true"')
	assert_string_contains(xml, '<conditions>')
	assert_string_contains(xml, '</conditions>')
	assert_string_contains(xml, '<condition number=')
	assert_string_contains(xml, 'type="jump"')
	assert_string_contains(xml, 'condition-coverage=')


func test_multiple_packages_sorted_by_directory():
	var map_a = GUTCheckScriptMap.new()
	map_a.path = "res://z_dir/z_script.gd"
	map_a.lines[1] = GUTCheckLineInfo.new(1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(map_a)

	var map_b = GUTCheckScriptMap.new()
	map_b.path = "res://a_dir/a_script.gd"
	map_b.lines[1] = GUTCheckLineInfo.new(1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(map_b)

	GUTCheckCollector.register_script(0, "res://z_dir/z_script.gd", map_a.probe_count, map_a)
	GUTCheckCollector.register_script(1, "res://a_dir/a_script.gd", map_b.probe_count, map_b)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	var a_pos := xml.find('name="a_dir"')
	var z_pos := xml.find('name="z_dir"')
	assert_gt(a_pos, -1, "a_dir package should be present")
	assert_gt(z_pos, -1, "z_dir package should be present")
	assert_lt(a_pos, z_pos, "a_dir should come before z_dir (sorted)")


func test_root_level_script_uses_dot_package_name():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://root_script.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://root_script.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'name="."')


func test_partial_branch_coverage_percentage():
	# Build if with true/false branches, only hit true
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/partial_branch.gd"

	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.BRANCH_IF)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)
	# Probe layout: 0=line1 exec, 1=line2 exec, 2=if-true branch, 3=if-false branch

	GUTCheckCollector.register_script(0, "res://src/partial_branch.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 1 exec (if line)
	GUTCheckCollector.hit(0, 1)  # line 2 exec (body)
	GUTCheckCollector.hit(0, 2)  # if-true branch probe
	# Don't hit probe 3 (if-false branch)
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	# Should have 50% (1/2) condition-coverage
	assert_string_contains(xml, 'condition-coverage="50% (1/2)"')


func test_branch_line_uses_branch_hits_for_line_coverage():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/branch_line_hits.gd"

	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.BRANCH_IF)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/branch_line_hits.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 1)  # body line
	GUTCheckCollector.hit(0, 2)  # if-true branch
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<line number="1" hits="1" branch="true"')


func test_function_with_open_ended_end_line():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/open_func.gd"

	var func_info = GUTCheckFunctionInfo.new("open_func", 5)
	# end_line stays -1 (open-ended)
	script_map.functions.append(func_info)

	script_map.lines[5] = GUTCheckLineInfo.new(
		5, GUTCheckScriptMap.LineType.FUNC_DEF, "open_func")
	script_map.lines[6] = GUTCheckLineInfo.new(
		6, GUTCheckScriptMap.LineType.EXECUTABLE, "open_func")
	script_map.lines[7] = GUTCheckLineInfo.new(
		7, GUTCheckScriptMap.LineType.EXECUTABLE, "open_func")
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/open_func.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 6
	GUTCheckCollector.hit(0, 1)  # line 7
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<method name="open_func"')
	# Both lines should appear inside the method's lines
	assert_string_contains(xml, '<line number="6"')
	assert_string_contains(xml, '<line number="7"')


func test_export_cobertura_with_source_root_writes_to_disk():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/disk_src.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/disk_src.gd", script_map.probe_count, script_map)

	var exporter = GUTCheckCoberturaExporter.new()
	var tmp_path := "user://test_cobertura_src_root.xml"
	var result := exporter.export_cobertura(tmp_path, "/my/root")
	assert_eq(result, OK)

	var file := FileAccess.open(tmp_path, FileAccess.READ)
	assert_not_null(file, "Output file should exist")
	if file:
		var content := file.get_as_text()
		file.close()
		assert_string_contains(content, '<source>/my/root</source>')
		DirAccess.remove_absolute(tmp_path)


func test_else_branch_derives_hits_from_body():
	# A block else: gets no probe of its own — the allocator binds its probe_id
	# to the first body line, so the else is covered iff that line ran.
	# indent_level must be set so resolve_derived accepts the body (deeper) as
	# belonging to the else block — otherwise binding is correctly refused and
	# this test would only pass vacuously.
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/else_derive.gd"

	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.BRANCH_IF)
	script_map.lines[1].indent_level = 0
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[2].indent_level = 1
	script_map.lines[3] = GUTCheckLineInfo.new(
		3, GUTCheckScriptMap.LineType.BRANCH_ELSE)
	script_map.lines[3].indent_level = 0
	script_map.lines[4] = GUTCheckLineInfo.new(
		4, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[4].indent_level = 1
	GUTCheckProbeAllocator.assign_all(script_map)
	# Probe layout: 0=line1 exec, 1=line2 exec, 2=line4 exec, 3=if-true,
	#               4=if-false. The else branch has no probe of its own — its
	#               probe_id is bound to line 4's probe (2).

	GUTCheckCollector.register_script(0, "res://src/else_derive.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 1 exec (if line)
	GUTCheckCollector.hit(0, 1)  # line 2 exec (if body)
	GUTCheckCollector.hit(0, 2)  # line 4 exec (else body) — also IS the else branch probe
	GUTCheckCollector.disable()

	# The else branch must be counted as covered via its body line probe.
	var hits: PackedInt32Array = GUTCheckCollector.get_hits()[0]
	var else_branch = null
	for b in script_map.branches:
		if b.line_number == 3:
			else_branch = b
	assert_not_null(else_branch, "else branch should exist")
	assert_eq(
		GUTCheckCoverageComputer.get_branch_hit_count(else_branch, hits),
		1, "else branch's probe is bound to the indented body line")

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	# The else branch should be detected as covered via body derivation
	# This tests _get_branch_data_for_line's BRANCH_ELSE derive path
	assert_string_contains(xml, 'branch="true"')
	assert_string_contains(xml, 'condition-coverage=')


func test_all_lines_covered_produces_rate_one():
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://src/full_cov.gd"
	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.EXECUTABLE)
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE)
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://src/full_cov.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)
	GUTCheckCollector.hit(0, 1)
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, 'line-rate="1.0000"')


func test_method_rates_reflect_coverage():
	# <method> elements previously hardcoded line-rate="0" branch-rate="0",
	# so Cobertura consumers that render method-level rates (Jenkins, some
	# GitLab/Azure views) showed 0% for every function.
	var script_map = GUTCheckScriptMap.new()
	script_map.path = "res://rates.gd"

	var covered = GUTCheckFunctionInfo.new("covered_func", 1)
	covered.end_line = 3
	script_map.functions.append(covered)
	var uncovered = GUTCheckFunctionInfo.new("uncovered_func", 5)
	uncovered.end_line = 7
	script_map.functions.append(uncovered)

	script_map.lines[1] = GUTCheckLineInfo.new(
		1, GUTCheckScriptMap.LineType.FUNC_DEF, "covered_func")
	script_map.lines[2] = GUTCheckLineInfo.new(
		2, GUTCheckScriptMap.LineType.EXECUTABLE, "covered_func")
	script_map.lines[3] = GUTCheckLineInfo.new(
		3, GUTCheckScriptMap.LineType.EXECUTABLE, "covered_func")
	script_map.lines[5] = GUTCheckLineInfo.new(
		5, GUTCheckScriptMap.LineType.FUNC_DEF, "uncovered_func")
	script_map.lines[6] = GUTCheckLineInfo.new(
		6, GUTCheckScriptMap.LineType.EXECUTABLE, "uncovered_func")
	GUTCheckProbeAllocator.assign_all(script_map)

	GUTCheckCollector.register_script(0, "res://rates.gd", script_map.probe_count, script_map)
	GUTCheckCollector.enable()
	GUTCheckCollector.hit(0, 0)  # line 2 only: covered_func is 1/2 lines
	GUTCheckCollector.disable()

	var exporter = GUTCheckCoberturaExporter.new()
	var xml = exporter.generate_cobertura()

	assert_string_contains(xml, '<method name="covered_func" signature="" line-rate="0.5000"')
	assert_string_contains(xml, '<method name="uncovered_func" signature="" line-rate="0.0000"')


func _tag_attr(xml: String, tag_start: String, attr: String) -> String:
	var tag_pos := xml.find(tag_start)
	if tag_pos == -1:
		return ""
	var marker := attr + '="'
	var attr_pos := xml.find(marker, tag_pos)
	if attr_pos == -1:
		return ""
	var val_start := attr_pos + marker.length()
	return xml.substr(val_start, xml.find('"', val_start) - val_start)


func test_method_rates_include_match_arm_branches():
	# else: and match-arm headers are branch-only lines: they carry branch
	# records but are not executable lines. The method walk must include
	# them, as the class-level stats do, or a method whose only branches
	# are match arms reports branch-rate="0" despite covered arms.
	var src := "extends RefCounted\n\nfunc pick(x):\n\tmatch x:\n\t\t1:\n\t\t\treturn 10\n\t\t_:\n\t\t\treturn 0\n"
	var result = GUTCheckInstrumenter.new().instrument(src, 0, "res://match_method.gd")
	assert_not_null(result, "match fixture must instrument")
	if result == null:
		return
	var script := GDScript.new()
	script.source_code = result.source
	assert_eq(script.reload(), OK, "instrumented match source must compile")
	GUTCheckCollector.register_script(0, "res://match_method.gd", result.probe_count, result.script_map)
	GUTCheckCollector.enable()
	var inst = script.new()
	inst.pick(1)
	GUTCheckCollector.disable()

	var xml: String = GUTCheckCoberturaExporter.new().generate_cobertura()
	var method_branch_rate := _tag_attr(xml, '<method name="pick"', "branch-rate")
	assert_ne(method_branch_rate, "0",
		"a covered match arm must count in the method's branch rate")
	assert_eq(method_branch_rate, _tag_attr(xml, '<class name="match_method"', "branch-rate"),
		"single-method script: method and class branch totals must agree")
	assert_eq(_tag_attr(xml, '<method name="pick"', "line-rate"),
		_tag_attr(xml, '<class name="match_method"', "line-rate"),
		"single-method script: method and class line totals must agree")
