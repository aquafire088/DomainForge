# DomainForge - Windows Server Automation
# AZ-900 Learning Project | Budget: ~$8-12/month with auto-shutdown

.PHONY: verify deploy status test teardown

verify:
	powershell -ExecutionPolicy Bypass -File scripts\verify.ps1

deploy:
	powershell -ExecutionPolicy Bypass -File scripts\deploy.ps1

status:
	powershell -ExecutionPolicy Bypass -File scripts\status.ps1

test:
	powershell -ExecutionPolicy Bypass -File scripts\test.ps1

teardown:
	powershell -ExecutionPolicy Bypass -File scripts\teardown.ps1
