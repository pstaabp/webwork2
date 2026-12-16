(() => {
	document.querySelectorAll('form[data-confirm]').forEach((form) => {
		form.addEventListener('submit', (event) => {
			if (!window.confirm(form.dataset.confirm)) event.preventDefault();
		});
	});

	const form = document.getElementById('course-request-form');
	const submitButton = document.getElementById('submit-request');
	if (!form || !submitButton) return;

	const requiredTextFields = form.querySelectorAll('input[required]');
	const updateSubmitButton = () => {
		const requiredTextFieldsAreFilled = Array.from(requiredTextFields).every((field) => field.value.trim() !== '');
		submitButton.disabled = !form.checkValidity() || !requiredTextFieldsAreFilled;
	};

	form.addEventListener('input', updateSubmitButton);
	form.addEventListener('change', updateSubmitButton);
	updateSubmitButton();
})();
