trigger CaseSchedulingTrigger on Case (after update) {
    CaseSchedulingTriggerHandler.afterUpdate(
        Trigger.new,
        Trigger.oldMap
    );
}