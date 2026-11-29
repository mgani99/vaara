/// Categories created the first time an organization opens the category
/// screens (only when orgs/{orgId}/TransactionCategoryType does not exist).
///
/// Cleaned from the ExpenseCategory export: empty / `""` values became "no
/// subcategories", "License " lost its trailing space, and two typos were
/// corrected ("Re Plubming", "Tax Filling"). Everything can be edited later
/// in the category manager.
class DefaultTransactionCategories {
  static const Map<String, List<String>> income = {
    'Rent': [],
    'Security Deposit': [],
    'Late Fee': [],
    'Utility': [],
    'Other': [],
  };

  static const Map<String, List<String>> expense = {
    'Acquisition': [],
    'Advertisement': ['RE Agent Fee', 'Section 8', 'Other'],
    'Capital Expense': [
      'Camera Installation',
      'Roof Installation',
      'Hot Water Heater',
      'Re-Plumbing',
      'Electric Upgrade',
      'Unit Redo',
    ],
    'Contractual Service': ['Trash Removal', 'Snow Removal', 'Camera Service'],
    'Distribution': [],
    'Donation': [],
    'Fees': ['Bank Fee', 'Registration Fee', 'Postal', 'Lead Inspection'],
    'Tax & Insurance': ['Property Tax', 'Insurance', 'Other Tax'],
    'License': ['Docusign', 'Tenant Background'],
    'Maintenance': ['Apartment Fix', 'Cleaning', 'Appliance'],
    'Meal and Entertainment': ['Meal', 'Travel', 'Hotel'],
    'Professional Fees': [
      'Legal Fee',
      'Eviction Fee',
      'Contract Review',
      'Tax Filing',
    ],
    'Rent Concession': [],
    'Supplies': [],
    'Utilities': ['Water', 'Electricity', 'Gas', 'Sewer', 'Internet'],
  };

  /// No defaults were provided for debt servicing; add yours in the manager.
  static const Map<String, List<String>> debt = {};
}