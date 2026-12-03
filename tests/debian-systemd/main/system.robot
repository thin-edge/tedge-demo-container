*** Settings ***
Resource    ../../resources/common.resource
Library    Cumulocity
Library    DeviceLibrary

Suite Setup    Set Main Device

*** Test Cases ***

SSH daemon should be running by default
    ${operation}=    Cumulocity.Execute Shell Command    sudo systemctl is-active ssh
    ${operation}=    Operation Should Be SUCCESSFUL    ${operation}

Test user should be present by default
    ${operation}=    Cumulocity.Execute Shell Command    grep -q iotadmin /etc/passwd
    ${operation}=    Operation Should Be SUCCESSFUL    ${operation}

Deployment flows should be installed by default
    Cumulocity.Device Should Have Installed Software    c8y/c8y-deploy-poll    c8y/c8y-deploy-status    c8y/c8y-deploy-operation
