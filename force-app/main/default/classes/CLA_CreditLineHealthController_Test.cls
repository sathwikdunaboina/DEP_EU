/*
* -----------------------------------------------------------------------------------------
* Apex Class Name     CLA_CreditLineHealthController_Test
* @Created Date       12-03-2026
* ------------------------------------------------------------------------------------------
* @description        Tests CLA_CreditLineHealthController. Health calculations are tested
*                     with in-memory records (summary and formula fields cannot be set by
*                     DML); the query path is tested with a Draft credit line.
* ------------------------------------------------------------------------------------------
*/
@isTest
private class CLA_CreditLineHealthController_Test {

    private static final Id FAKE_ACCOUNT_ID = Id.valueOf('001000000000001AAA');
    private static final Id OTHER_ACCOUNT_ID = Id.valueOf('001000000000002AAA');
    private static Integer iFakeIdCounter = 1;

    @testSetup static void setUpData() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Account oAccount = new Account(Name = 'CLA health test account', BillingCountry = 'Netherlands');
            insert oAccount;

            CLA_Credit_Line__c oCreditLine = new CLA_Credit_Line__c();
            oCreditLine.CLA_Account__c = oAccount.Id;
            oCreditLine.CLA_Credit_Line_Description__c = 'health test credit line';
            oCreditLine.CLA_Country__c = 'NL';
            oCreditLine.CLA_Type__c = 'Amortizing';
            oCreditLine.CLA_Currency__c = 'EUR';
            oCreditLine.CLA_Max_Allowed_Group_Exposure__c = 1000;
            oCreditLine.CLA_Approved_Limit__c = 1000;
            oCreditLine.CLA_Expiry_Date__c = Date.today().addDays(7);
            oCreditLine.CLA_Primary_Customer_Name__c = 'CLA health test account';
            oCreditLine.CLA_VFS_Customer_Number__c = '1234567890';
            oCreditLine.CLA_Activation_Date__c = Date.today().addDays(-1);
            oCreditLine.CLA_Company_Identification_Number__c = UUID.randomUUID().toString();
            insert oCreditLine;
        }
    }

    private static CLA_Credit_Line__c fakeLine(Id accountId, String sStatus, String sCurrency,
            Decimal dLimit, Decimal dDrawn, Date dExpiry) {
        String sId = CLA_Credit_Line__c.SObjectType.getDescribe().getKeyPrefix()
            + String.valueOf(iFakeIdCounter++).leftPad(12, '0');
        Map<String, Object> mapFields = new Map<String, Object>{
            'attributes' => new Map<String, Object>{ 'type' => 'CLA_Credit_Line__c' },
            'Id' => sId,
            'Name' => 'CL-' + sId.right(4),
            'CLA_Account__c' => accountId,
            'CLA_Status__c' => sStatus,
            'CLA_Currency__c' => sCurrency,
            'CLA_Approved_Limit__c' => dLimit,
            'CLA_Total_Drawn_Amount__c' => dDrawn,
            'CLA_Remaining_Amount__c' => (dLimit == null || dDrawn == null) ? null : dLimit - dDrawn,
            'CLA_Expiry_Date__c' => dExpiry,
            'CLA_Credit_Line_Consumption_Count__c' => 2
        };
        return (CLA_Credit_Line__c) JSON.deserialize(JSON.serialize(mapFields), CLA_Credit_Line__c.class);
    }

    private static void assertNumber(Decimal dExpected, Decimal dActual) {
        assertNumber(dExpected, dActual, null);
    }

    private static void assertNumber(Decimal dExpected, Decimal dActual, String sMessage) {
        Assert.isTrue(dExpected == dActual, (sMessage == null ? '' : sMessage + ': ')
            + 'expected ' + dExpected + ' but was ' + dActual);
    }

    private static CLA_CreditLineHealthController.Settings defaultSettings() {
        return new CLA_CreditLineHealthController.Settings(null, null, null);
    }

    @isTest
    static void testHealthLevels() {
        Date dToday = Date.today();
        CLA_CreditLineHealthController.Settings oSettings = defaultSettings();

        CLA_CreditLineHealthController.CreditLineHealth oOk = CLA_CreditLineHealthController.toHealth(
            FAKE_ACCOUNT_ID, fakeLine(FAKE_ACCOUNT_ID, 'Approved', 'EUR', 1000, 500, dToday.addDays(365)), oSettings, dToday);
        CLA_CreditLineHealthController.CreditLineHealth oWarning = CLA_CreditLineHealthController.toHealth(
            FAKE_ACCOUNT_ID, fakeLine(FAKE_ACCOUNT_ID, 'Approved', 'EUR', 1000, 800, dToday.addDays(365)), oSettings, dToday);
        CLA_CreditLineHealthController.CreditLineHealth oCritical = CLA_CreditLineHealthController.toHealth(
            FAKE_ACCOUNT_ID, fakeLine(OTHER_ACCOUNT_ID, 'Approved', 'EUR', 1000, 950, dToday.addDays(30)), oSettings, dToday);
        CLA_CreditLineHealthController.CreditLineHealth oSuspended = CLA_CreditLineHealthController.toHealth(
            FAKE_ACCOUNT_ID, fakeLine(FAKE_ACCOUNT_ID, 'Suspended', 'EUR', 1000, 990, dToday.addDays(30)), oSettings, dToday);

        Assert.areEqual('ok', oOk.healthLevel);
        assertNumber(50.0, oOk.utilisationPercent);
        Assert.isTrue(oOk.isPrimaryCustomer);
        Assert.isFalse(oOk.expiringSoon);
        Assert.areEqual(2, oOk.consumptionCount);

        Assert.areEqual('warning', oWarning.healthLevel, '80% equals the warning threshold');
        Assert.areEqual('critical', oCritical.healthLevel);
        Assert.isFalse(oCritical.isPrimaryCustomer, 'Linked as credit line customer, not primary');
        Assert.isTrue(oCritical.expiringSoon);
        Assert.areEqual(30, oCritical.daysToExpiry);

        Assert.areEqual('inactive', oSuspended.healthLevel, 'Only Approved lines get a utilisation health');
        Assert.isFalse(oSuspended.expiringSoon, 'Only Approved lines are flagged as expiring');
    }

    @isTest
    static void testUtilisationEdgeCases() {
        Assert.isNull(CLA_CreditLineHealthController.utilisation(0, 0));
        Assert.isNull(CLA_CreditLineHealthController.utilisation(null, null));
        assertNumber(100, CLA_CreditLineHealthController.utilisation(10, 0), 'Drawn with no limit is fully used');
        assertNumber(33.3, CLA_CreditLineHealthController.utilisation(1, 3));
        assertNumber(120.0, CLA_CreditLineHealthController.utilisation(1200, 1000), 'Over-drawn lines exceed 100%');
    }

    @isTest
    static void testSettingsDefaultsAndSwap() {
        CLA_CreditLineHealthController.Settings oDefaults = defaultSettings();
        assertNumber(80, oDefaults.warningPercent);
        assertNumber(90, oDefaults.criticalPercent);
        Assert.areEqual(60, oDefaults.expiryWarningDays);

        CLA_CreditLineHealthController.Settings oSwapped = new CLA_CreditLineHealthController.Settings(95, 70, 10);
        assertNumber(70, oSwapped.warningPercent, 'Thresholds entered the wrong way round are swapped');
        assertNumber(95, oSwapped.criticalPercent);
        Assert.areEqual(10, oSwapped.expiryWarningDays);
    }

    @isTest
    static void testSummaryTotalsAndSorting() {
        Date dToday = Date.today();
        List<CLA_Credit_Line__c> listLines = new List<CLA_Credit_Line__c>{
            fakeLine(FAKE_ACCOUNT_ID, 'Approved', 'EUR', 1000, 100, dToday.addDays(200)),
            fakeLine(FAKE_ACCOUNT_ID, 'Approved', 'EUR', 1000, 950, dToday.addDays(20)),
            fakeLine(FAKE_ACCOUNT_ID, 'Approved', 'SEK', 5000, 4000, dToday.addDays(400)),
            fakeLine(FAKE_ACCOUNT_ID, 'Under Review', 'SEK', 9000, 0, null)
        };

        Test.startTest();
        CLA_CreditLineHealthController.HealthSummary oSummary =
            CLA_CreditLineHealthController.buildSummary(FAKE_ACCOUNT_ID, listLines, defaultSettings(), dToday);
        Test.stopTest();

        Assert.areEqual(4, oSummary.lines.size());
        Assert.areEqual('critical', oSummary.lines[0].healthLevel, 'Most urgent line first');
        Assert.areEqual('warning', oSummary.lines[1].healthLevel);
        Assert.areEqual('ok', oSummary.lines[2].healthLevel);
        Assert.areEqual('inactive', oSummary.lines[3].healthLevel);
        Assert.areEqual(1, oSummary.criticalCount);
        Assert.areEqual(1, oSummary.warningCount);
        Assert.areEqual(1, oSummary.expiringSoonCount);

        Assert.areEqual(2, oSummary.totals.size(), 'One total per currency, never mixed');
        for (CLA_CreditLineHealthController.CurrencyTotal oTotal : oSummary.totals) {
            if (oTotal.currencyCode == 'EUR') {
                assertNumber(2000, oTotal.approvedLimit);
                assertNumber(1050, oTotal.drawnAmount);
                assertNumber(950, oTotal.remainingAmount);
                assertNumber(52.5, oTotal.utilisationPercent);
                Assert.areEqual(2, oTotal.lineCount);
            } else {
                Assert.areEqual('SEK', oTotal.currencyCode);
                assertNumber(5000, oTotal.approvedLimit, 'Under Review lines are not counted in totals');
                Assert.areEqual(1, oTotal.lineCount);
            }
        }
    }

    @isTest
    static void testGetCreditLineHealthForAccount() {
        Account oAccount = [SELECT Id FROM Account WHERE Name = 'CLA health test account' LIMIT 1];

        Test.startTest();
        CLA_CreditLineHealthController.HealthSummary oSummary =
            CLA_CreditLineHealthController.getCreditLineHealth(oAccount.Id, 75, 95, 30, false);
        Test.stopTest();

        Assert.areEqual(1, oSummary.lines.size(), 'The Draft line linked to the Account is returned once');
        Assert.areEqual('inactive', oSummary.lines[0].healthLevel);
        Assert.isTrue(oSummary.lines[0].isPrimaryCustomer);
        Assert.areEqual('EUR', oSummary.lines[0].currencyCode);
        assertNumber(75, oSummary.warningPercent);
        assertNumber(95, oSummary.criticalPercent);
        Assert.areEqual(30, oSummary.expiryWarningDays);
        Assert.areEqual(0, oSummary.totals.size(), 'Draft lines are not in the totals');
    }

    @isTest
    static void testGetCreditLineHealthWithoutLines() {
        Account oAccount = new Account(Name = 'No credit lines', BillingCountry = 'Netherlands');
        insert oAccount;

        CLA_CreditLineHealthController.HealthSummary oSummary =
            CLA_CreditLineHealthController.getCreditLineHealth(oAccount.Id, null, null, null, true);
        Assert.areEqual(0, oSummary.lines.size());
    }

    @isTest
    static void testGetCreditLineHealthRequiresAccountId() {
        try {
            CLA_CreditLineHealthController.getCreditLineHealth(null, null, null, null, false);
            Assert.fail('Expected an exception for a missing Account Id');
        } catch (AuraHandledException e) {
            Assert.isNotNull(e.getMessage());
        }
    }
}
