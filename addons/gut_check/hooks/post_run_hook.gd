extends GutHookScript
## GUTCheck post-run hook. Exports coverage data and prints summary.
##
## Configure in .gutconfig.json:
##   "post_run_script": "res://addons/gut_check/hooks/post_run_hook.gd"


func run():
	var gut_check := GUTCheck.new()
	gut_check.load_config()

	GUTCheckCollector.unlock()
	GUTCheckCollector.disable()
	gut_check.print_summary(gut.logger)

	var err := gut_check.export_coverage()
	if err != OK:
		gut.logger.error("GUTCheck: Failed to export coverage (error %d)" % err)

	var cobertura_err := gut_check.export_cobertura()
	if cobertura_err != OK:
		gut.logger.error("GUTCheck: Failed to export Cobertura XML (error %d)" % cobertura_err)

	var failures := gut_check.gate_failures()
	if not failures.is_empty():
		for reason: String in failures:
			gut.logger.warn("GUTCheck: " + reason)
		set_exit_code(1)
