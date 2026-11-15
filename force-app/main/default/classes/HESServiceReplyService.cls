public with sharing class HESServiceReplyService {
    public class ServiceReplyException extends Exception {}

    public static String generateReply(
        Id caseId,
        String coveragePosition
    ) {
        if (caseId == null || String.isBlank(coveragePosition)) {
            throw new ServiceReplyException(
                'A Case ID and coverage position are required.'
            );
        }

        // Check the running user's access to the Case and its fields.
        List<Case> cases = [
            SELECT Id, Equipment__c
            FROM Case
            WHERE Id = :caseId
            WITH USER_MODE
            LIMIT 1
        ];

        if (cases.isEmpty() || cases[0].Equipment__c == null) {
            throw new ServiceReplyException(
                'The Case is unavailable or has no linked Equipment.'
            );
        }

        Id equipmentId = cases[0].Equipment__c;

        // Check access to the linked Equipment.
        List<Equipment__c> equipmentRecords = [
            SELECT Id
            FROM Equipment__c
            WHERE Id = :equipmentId
            WITH USER_MODE
            LIMIT 1
        ];

        if (equipmentRecords.isEmpty()) {
            throw new ServiceReplyException(
                'The linked Equipment is unavailable.'
            );
        }

        Map<String, ConnectApi.WrappedValue> inputs =
            new Map<String, ConnectApi.WrappedValue>();

        ConnectApi.WrappedValue caseInput =
            new ConnectApi.WrappedValue();
        caseInput.value = new Map<String, String>{
            'id' => String.valueOf(caseId)
        };
        inputs.put('Input.Case', caseInput);

        ConnectApi.WrappedValue equipmentInput =
            new ConnectApi.WrappedValue();
        equipmentInput.value = new Map<String, String>{
            'id' => String.valueOf(equipmentId)
        };
        inputs.put('Input.Equipment', equipmentInput);

        ConnectApi.WrappedValue coverageInput =
            new ConnectApi.WrappedValue();
        coverageInput.value = coveragePosition;
        inputs.put('Input.CoveragePosition', coverageInput);

        ConnectApi.EinsteinPromptTemplateGenerationsInput request =
            new ConnectApi.EinsteinPromptTemplateGenerationsInput();
        request.inputParams = inputs;
        request.isPreview = false;
        request.additionalConfig =
            new ConnectApi.EinsteinLlmAdditionalConfigInput();
        request.additionalConfig.applicationName = 'PromptBuilderPreview';

        ConnectApi.EinsteinPromptTemplateGenerationsRepresentation result =
            ConnectApi.EinsteinLLM.generateMessagesForPromptTemplate(
                'HES_Draft_Service_Reply',
                request
            );

        if (result.generations == null || result.generations.isEmpty()) {
            throw new ServiceReplyException(
                'The prompt template returned no draft.'
            );
        }

        return result.generations[0].text;
    }
}