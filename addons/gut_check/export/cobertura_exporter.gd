class_name GUTCheckCoberturaExporter
## Generates Cobertura XML from coverage data collected by GUTCheckCollector.
##
## Cobertura DTD: http://cobertura.sourceforge.net/xml/coverage-04.dtd
## Compatible with Codecov, GitHub Actions, and other CI tools.


## Export coverage data to a Cobertura XML file. Returns OK on success.
func export_cobertura(output_path: String, source_root: String = "") -> int:
	var content := generate_cobertura(source_root)
	return GUTCheckPathUtil.write_file(output_path, content)


## Generate the Cobertura XML string without writing to disk.
func generate_cobertura(source_root: String = "") -> String:
	var script_paths := GUTCheckCollector.get_script_paths()
	var all_hits := GUTCheckCollector.get_hits()
	var all_maps := GUTCheckCollector.get_script_maps()

	var total_lines_valid := 0
	var total_lines_covered := 0
	var total_branches_valid := 0
	var total_branches_covered := 0

	# Group scripts by directory (package)
	var packages: Dictionary = {}  # dir_path -> Array of {sid, path, hits, map}
	for sid: int in script_paths:
		var path: String = script_paths[sid]
		var hits: PackedInt32Array = all_hits.get(sid, PackedInt32Array())
		var script_map = all_maps.get(sid)
		if script_map == null:
			continue
		var context := GUTCheckCoverageComputer.build_script_context(script_map, hits)
		var stats := _compute_script_stats(hits, context)

		var dir := path.get_base_dir()
		if not packages.has(dir):
			packages[dir] = []
		packages[dir].append({
			"sid": sid,
			"path": path,
			"hits": hits,
			"map": script_map,
			"context": context,
			"stats": stats,
		})

	# Build XML
	var xml := PackedStringArray()
	xml.append('<?xml version="1.0" ?>')
	xml.append('<!DOCTYPE coverage SYSTEM "http://cobertura.sourceforge.net/xml/coverage-04.dtd">')

	# First pass: compute totals
	for dir: String in packages:
		for entry in packages[dir]:
			var stats: Dictionary = entry.stats
			total_lines_valid += stats.lines_valid
			total_lines_covered += stats.lines_covered
			total_branches_valid += stats.branches_valid
			total_branches_covered += stats.branches_covered

	var line_rate := _rate(total_lines_covered, total_lines_valid)
	var branch_rate := _rate(total_branches_covered, total_branches_valid)
	var timestamp := int(Time.get_unix_time_from_system())

	xml.append('<coverage line-rate="%s" branch-rate="%s" lines-covered="%d" lines-valid="%d" branches-covered="%d" branches-valid="%d" complexity="0" version="1.0" timestamp="%d">' % [
		line_rate, branch_rate, total_lines_covered, total_lines_valid,
		total_branches_covered, total_branches_valid, timestamp])

	if source_root != "":
		xml.append('  <sources>')
		xml.append('    <source>%s</source>' % _escape_xml(source_root))
		xml.append('  </sources>')

	xml.append('  <packages>')

	# Emit packages
	var pkg_dirs := packages.keys()
	pkg_dirs.sort()
	for dir: String in pkg_dirs:
		var entries: Array = packages[dir]
		var pkg_lines_valid := 0
		var pkg_lines_covered := 0
		var pkg_branches_valid := 0
		var pkg_branches_covered := 0

		for entry in entries:
			var stats: Dictionary = entry.stats
			pkg_lines_valid += stats.lines_valid
			pkg_lines_covered += stats.lines_covered
			pkg_branches_valid += stats.branches_valid
			pkg_branches_covered += stats.branches_covered

		var pkg_name := GUTCheckPathUtil.strip_res_prefix(dir).replace("/", ".")
		if pkg_name == "":
			pkg_name = "."

		xml.append('    <package name="%s" line-rate="%s" branch-rate="%s" complexity="0">' % [
			_escape_xml(pkg_name),
			_rate(pkg_lines_covered, pkg_lines_valid),
			_rate(pkg_branches_covered, pkg_branches_valid)])
		xml.append('      <classes>')

		for entry in entries:
			_emit_class(xml, entry.path, entry.map, entry.hits, entry.context, entry.stats)

		xml.append('      </classes>')
		xml.append('    </package>')

	xml.append('  </packages>')
	xml.append('</coverage>')

	return "\n".join(xml) + "\n"


func _emit_class(xml: PackedStringArray, path: String, script_map, hits: PackedInt32Array, context: Dictionary, stats: Dictionary) -> void:
	var class_name_str := path.get_file().get_basename()
	var filename := GUTCheckPathUtil.strip_res_prefix(path)

	xml.append('        <class name="%s" filename="%s" line-rate="%s" branch-rate="%s" complexity="0">' % [
		_escape_xml(class_name_str), _escape_xml(filename),
		_rate(stats.lines_covered, stats.lines_valid),
		_rate(stats.branches_covered, stats.branches_valid)])

	# Index the measurable branches by line once per class; every emitted
	# line looks its branches up here instead of rescanning the whole list.
	var branch_index: Dictionary = {}
	for b in GUTCheckCoverageComputer.measurable_branches(script_map, hits):
		if not branch_index.has(b.line_number):
			branch_index[b.line_number] = []
		branch_index[b.line_number].append(b)

	# Methods
	xml.append('          <methods>')
	for func_info in script_map.functions:
		_emit_method(xml, func_info, branch_index, hits, context)
	xml.append('          </methods>')

	# All lines
	xml.append('          <lines>')
	_emit_lines(xml, branch_index, hits, context)
	xml.append('          </lines>')

	xml.append('        </class>')


func _emit_method(xml: PackedStringArray, func_info, branch_index: Dictionary, hits: PackedInt32Array, context: Dictionary) -> void:
	var name: String = GUTCheckCoverageComputer.qualified_func_name(func_info)

	# Walk the method's lines once to total its rates before emitting the
	# <method> element, since the rates sit on the opening tag. Walk da_lines
	# (executable + branch-only lines), as the class-level stats do: else: and
	# match-arm headers carry branches, and exec_lines leaves them out.
	var method_lines: Array[Dictionary] = []
	var lines_valid := 0
	var lines_covered := 0
	var branches_valid := 0
	var branches_covered := 0
	var search_start := GUTCheckCoverageComputer.function_search_start(func_info)
	for line_num in context.da_lines:
		if line_num >= search_start and (func_info.end_line == -1 or line_num <= func_info.end_line):
			var hit_count := GUTCheckCoverageComputer.context_line_hit_count(
				line_num, context, hits)
			var branch_data := _get_branch_data_for_line(line_num, branch_index, hits)
			lines_valid += 1
			if hit_count > 0:
				lines_covered += 1
			if not branch_data.is_empty():
				branches_valid += branch_data.total
				branches_covered += branch_data.covered
			method_lines.append({"line_num": line_num, "hit_count": hit_count, "branch_data": branch_data})

	xml.append('            <method name="%s" signature="" line-rate="%s" branch-rate="%s" complexity="0">' % [
		_escape_xml(name), _rate(lines_covered, lines_valid), _rate(branches_covered, branches_valid)])
	xml.append('              <lines>')

	for ml in method_lines:
		_emit_line_element(xml, ml.line_num, ml.hit_count, ml.branch_data, "                ")

	xml.append('              </lines>')
	xml.append('            </method>')


func _emit_lines(xml: PackedStringArray, branch_index: Dictionary, hits: PackedInt32Array, context: Dictionary) -> void:
	# Executable lines + branch-only lines (else:, match arms), matching LCOV and
	# the console summary so the formats agree on the line set. See collect_da_lines.
	for line_num in context.da_lines:
		var hit_count := GUTCheckCoverageComputer.context_line_hit_count(
			line_num, context, hits)
		var branch_data := _get_branch_data_for_line(line_num, branch_index, hits)
		_emit_line_element(xml, line_num, hit_count, branch_data, "            ")


func _emit_line_element(xml: PackedStringArray, line_num: int, hit_count: int, branch_data: Dictionary, indent: String) -> void:
	if branch_data.is_empty():
		xml.append('%s<line number="%d" hits="%d" branch="false"/>' % [indent, line_num, hit_count])
	else:
		var covered: int = branch_data.covered
		var total: int = branch_data.total
		var cond_pct := int(GUTCheckCoverageComputer.pct(covered, total))
		xml.append('%s<line number="%d" hits="%d" branch="true" condition-coverage="%d%% (%d/%d)">' % [
			indent, line_num, hit_count, cond_pct, covered, total])
		xml.append('%s  <conditions>' % indent)
		for i in range(branch_data.conditions.size()):
			var cond: Dictionary = branch_data.conditions[i]
			xml.append('%s    <condition number="%d" type="jump" coverage="%d%%"/>' % [
				indent, i, cond.coverage_pct])
		xml.append('%s  </conditions>' % indent)
		xml.append('%s</line>' % indent)


func _get_branch_data_for_line(line_num: int, branch_index: Dictionary, hits: PackedInt32Array) -> Dictionary:
	var line_branches: Array = branch_index.get(line_num, [])
	if line_branches.size() == 0:
		return {}

	var total := line_branches.size()
	var covered := 0
	var conditions: Array = []

	for b in line_branches:
		var h := GUTCheckCoverageComputer.get_branch_hit_count(b, hits)

		if h > 0:
			covered += 1
		conditions.append({"coverage_pct": 100 if h > 0 else 0})

	return {"total": total, "covered": covered, "conditions": conditions}


func _compute_script_stats(hits: PackedInt32Array, context: Dictionary) -> Dictionary:
	# Match LCOV/console: count executable + branch-only lines. See collect_da_lines.
	var da_lines: Array[int] = context.da_lines
	var lines_valid: int = da_lines.size()
	var lines_covered := 0
	for ln in da_lines:
		if GUTCheckCoverageComputer.context_line_hit_count(ln, context, hits) > 0:
			lines_covered += 1

	var script_map = context.get("script_map")
	var branches: Array = GUTCheckCoverageComputer.measurable_branches(script_map, hits)
	var branches_valid: int = branches.size()
	var branches_covered := 0
	for b in branches:
		if GUTCheckCoverageComputer.get_branch_hit_count(b, hits) > 0:
			branches_covered += 1

	return {
		"lines_valid": lines_valid,
		"lines_covered": lines_covered,
		"branches_valid": branches_valid,
		"branches_covered": branches_covered,
	}


func _rate(covered: int, total: int) -> String:
	if total == 0:
		return "0"
	return "%.4f" % (float(covered) / float(total))


func _escape_xml(text: String) -> String:
	return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;").replace("'", "&apos;")
