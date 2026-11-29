import 'dart:async';

import 'package:flutter/material.dart';
import 'package:my_app/property/domain/property_type.dart';

import 'package:my_app/property/service/lease_details_service.dart';
import 'package:my_app/property/service/property_service.dart';
import 'package:my_app/property/service/tenant_service.dart';
import 'package:my_app/property/service/unit_service.dart';
import 'package:my_app/session/app_data.dart';

import '../domain/property_model.dart';

/// One unit to create together with a new property (the wizard builds these).
class UnitDraft {
  final String name;

  /// Apartment | Commercial | ...
  final String type;
  final int? bedrooms;
  final double? bathrooms;
  final double? sqft;

  const UnitDraft({
    required this.name,
    this.type = "Apartment",
    this.bedrooms,
    this.bathrooms,
    this.sqft,
  });

  UnitDraft copyWith({
    String? name,
    int? bedrooms,
    double? bathrooms,
    double? sqft,
  }) =>
      UnitDraft(
        name: name ?? this.name,
        type: type,
        bedrooms: bedrooms ?? this.bedrooms,
        bathrooms: bathrooms ?? this.bathrooms,
        sqft: sqft ?? this.sqft,
      );
}

class PropertyCreationController extends ChangeNotifier {
  final PropertyService service;
  final UnitService unitService;
  final LeaseDetailsService ldService;
  final TenantService tenantService;

  bool saving = false;

  /// What the screen shows under the spinner while saving.
  String progress = '';

  void _say(String text) {
    progress = text;
    notifyListeners();
  }

  PropertyCreationController({
    required this.service,
    required this.unitService,
    required this.ldService,
    required this.tenantService,
  });

  /// Creates the property, its unit(s) and, for a single-family home with a
  /// rent, the lease and tenant. Returns the new property id.
  ///
  /// [units] (multi-family / commercial) lists the units to create. Without
  /// it, [numUnits] plain units are created like before.
  ///
  /// Errors are thrown so the screen can tell the person (they used to be
  /// swallowed and an empty id returned).
  Future<String> createProperty({
    required AppSession session,
    required String name,
    required String address,
    required String type,
    int? numUnits,
    double? sqft,
    String? buildingType,
    double? rent,
    String? tenantName,
    String? tenantEmail,
    String? city,
    String? state,
    int? bedrooms,
    double? bathrooms,
    List<UnitDraft>? units,
  }) async {
    saving = true;
    progress = 'Creating property…';
    notifyListeners();
    try {
      // Never spin forever: if the database does not answer, say so.
      return await _createAll(
        session: session,
        name: name,
        address: address,
        type: type,
        numUnits: numUnits,
        sqft: sqft,
        buildingType: buildingType,
        rent: rent,
        tenantName: tenantName,
        tenantEmail: tenantEmail,
        city: city,
        state: state,
        bedrooms: bedrooms,
        bathrooms: bathrooms,
        units: units,
      ).timeout(
        const Duration(seconds: 60),
        onTimeout: () => throw TimeoutException(
            'No answer from the server. Check your connection, then look in '
            'your property list before trying again.'),
      );
    } finally {
      saving = false;
      progress = '';
      notifyListeners();
    }
  }

  Future<String> _createAll({
    required AppSession session,
    required String name,
    required String address,
    required String type,
    int? numUnits,
    double? sqft,
    String? buildingType,
    double? rent,
    String? tenantName,
    String? tenantEmail,
    String? city,
    String? state,
    int? bedrooms,
    double? bathrooms,
    List<UnitDraft>? units,
  }) async {
    String propId = "";

    {
      propId = await service.createProperty(
        session: session,
        name: name,
        address: address,
        city: city,
        state: state,
        type: type,
        numUnits: units?.length ?? numUnits,
        sqft: sqft,
        rent: rent,
      );
      final orgId = session.activeOrgId!;
      final createdTime = DateTime.now().millisecondsSinceEpoch;

      if (type == mapPropertyType(PropertyType.sfm)) {
        final unit = UnitModel(
          unitId: "", // repo generates this
          orgId: orgId,
          propertyId: propId,
          type: "Apartment",
          name: "$name - Main Unit",
          bedrooms: bedrooms,
          bathrooms: bathrooms,
          sqft: sqft,
          createdAt: createdTime,
        );
        _say('Creating unit…');
        final unitModel = await unitService.createUnit(orgId, unit);
        if (rent != null) {
          _say('Setting up the lease…');
          final lease = LeaseDetailsModel(
            leaseId: '',
            propertyId: propId,
            unitId: unitModel.unitId,
            tenantIds: [],
            startDateEpoch: 0,
            endDateEpoch: 0,
            rentAmount: rent,
            createdAt: createdTime,
            updatedAt: createdTime,
            orgId: orgId,
          );
          final newLease = await ldService.createLease(orgId, lease);
          await unitService.repo.updateUnitField(
            orgId: orgId,
            unitId: unitModel.unitId,
            field: "currentLeaseId",
            value: newLease.leaseId,
          );

          if (tenantName != null &&
              tenantName.isNotEmpty &&
              tenantEmail != null &&
              tenantEmail.isNotEmpty) {
            final tenant = TenantModel(
              tenantId: "",
              orgId: orgId,
              name: tenantName,
              email: tenantEmail,
              phone: "",
              createdAt: createdTime,
            );
            final tenantId = await tenantService.createTenant(tenant);
            await ldService.repo.updateLeaseField(
              orgId: orgId,
              leaseId: newLease.leaseId,
              field: "tenantIds",
              value: [tenantId],
            );
          }
        }
      } else {
        final drafts = units ??
            [
              for (var i = 1; i <= (numUnits ?? 0); i++)
                UnitDraft(name: "$name - Unit $i", sqft: sqft),
            ];

        // All units at once: one after another would be two network round
        // trips per unit and looks like a freeze for a big building.
        var done = 0;
        _say('Creating ${drafts.length} unit${drafts.length == 1 ? '' : 's'}…');
        await Future.wait([
          for (final d in drafts)
            unitService
                .createUnit(
                  orgId,
                  UnitModel(
                    unitId: "",
                    orgId: orgId,
                    propertyId: propId,
                    type: d.type,
                    name: d.name,
                    bedrooms: d.bedrooms,
                    bathrooms: d.bathrooms,
                    sqft: d.sqft,
                    createdAt: createdTime,
                  ),
                )
                .then((_) {
              done++;
              _say('Created $done of ${drafts.length} units…');
            }),
        ]);
      }
    }
    return propId;
  }
}
