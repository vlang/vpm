module main

import os
import usecase.package

fn test_package_name_input_matches_server_limit() {
	assert max_package_name_len == package.max_name_len
	for template in ['templates/new.html', 'templates/edit.html'] {
		content := os.read_file(os.join_path(@VMODROOT, template))!
		assert content.contains('maxlength=@max_package_name_len'), '${template} must use the shared package-name limit'
	}
}
