if (navigator.clipboard) {
    for (const button of document.querySelectorAll('button[data-copy]')) {
        const command = document.getElementById(button.dataset.copy);
        const label = button.querySelector('[data-copy-label]');
        const defaultLabel = label.textContent;
        let reset;

        button.hidden = false;
        button.addEventListener('click', async () => {
            clearTimeout(reset);
            try {
                await navigator.clipboard.writeText(command.textContent.trim());
                label.textContent = 'Copied';
            } catch {
                label.textContent = 'Copy failed';
            }
            reset = setTimeout(() => { label.textContent = defaultLabel; }, 2500);
        });
    }
}
