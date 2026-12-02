/// Pairs relation fields into relations.
library;

import 'package:pfc_schema/src/diagnostics/diagnostic.dart';
import 'package:pfc_schema/src/resolver/arguments.dart';
import 'package:pfc_schema/src/resolver/drafts.dart';
import 'package:pfc_schema/src/schema/field.dart';
import 'package:pfc_schema/src/schema/relation.dart';

/// Resolves every relation of a schema.
///
/// A relation always has two sides, one relation field on each model (two
/// fields of the same model for a self-relation). The sides are paired by the
/// name written in `@relation("...")`; fields without a name form the single
/// unnamed relation between their two models. This follows Prisma:
///
/// - both sides are lists: an implicit many-to-many relation, kept in a join
///   table called `_<relation name>` with columns `A` and `B`;
/// - one side is a list: a one-to-many relation whose foreign key is declared
///   by `fields:` / `references:` on the other side;
/// - neither side is a list: a one-to-one relation whose foreign key is
///   declared on exactly one side.
///
/// A relation without a written name is called `<A>To<B>`, the two model
/// names in lexicographic order.
final class RelationResolver {
  RelationResolver({
    required List<ModelDraft> models,
    required Map<String, ModelDraft> modelsByName,
    required DiagnosticSink diagnostics,
  })  : _models = models,
        _modelsByName = modelsByName,
        _diagnostics = diagnostics;

  final List<ModelDraft> _models;
  final Map<String, ModelDraft> _modelsByName;
  final DiagnosticSink _diagnostics;

  final List<Relation> _relations = [];

  /// Pair all relation fields. Fills in [ModelDraft.resolvedRelations] and
  /// returns the relations in the order their first field is declared.
  List<Relation> resolve() {
    // Group the fields that can belong together: same pair of models, same
    // written name (or both unnamed).
    final groups = <String, List<PendingRelationField>>{};
    for (final model in _models) {
      for (final field in model.relations) {
        if (!_modelsByName.containsKey(field.target)) continue;
        groups.putIfAbsent(_groupKey(field), () => []).add(field);
      }
    }

    for (final group in groups.values) {
      _resolveGroup(group);
    }
    return _relations;
  }

  static String _groupKey(PendingRelationField field) {
    final models = [field.owner.name, field.target]..sort();
    // \u0000 cannot appear in a name, so the parts cannot run together.
    return '${models[0]}\u0000${models[1]}\u0000${field.name ?? ''}';
  }

  static String _relationName(PendingRelationField field) {
    final written = field.name;
    if (written != null) return written;
    final models = [field.owner.name, field.target]..sort();
    return '${models[0]}To${models[1]}';
  }

  void _resolveGroup(List<PendingRelationField> group) {
    final first = group.first;
    final isSelfRelation = first.owner.name == first.target;

    PendingRelationField? left;
    PendingRelationField? right;

    if (isSelfRelation) {
      if (group.length == 2) {
        left = group[0];
        right = group[1];
      } else if (group.length == 1) {
        _missingOpposite(first);
      } else {
        _ambiguous(group);
      }
    } else {
      final fromFirst =
          group.where((f) => f.owner.name == first.owner.name).toList();
      final fromOther =
          group.where((f) => f.owner.name != first.owner.name).toList();
      if (fromFirst.length == 1 && fromOther.length == 1) {
        left = fromFirst.single;
        right = fromOther.single;
      } else {
        if (fromFirst.length > 1) _ambiguous(fromFirst);
        if (fromOther.length > 1) _ambiguous(fromOther);
        if (fromOther.isEmpty && fromFirst.length == 1) {
          _missingOpposite(fromFirst.single);
        }
      }
    }

    if (left == null || right == null) {
      // Keep the fields in the model so the rest of the schema still
      // resolves; they just have no opposite side.
      for (final field in group) {
        _emitField(field, opposite: null, ownsKey: false);
      }
      return;
    }

    _pair(left, right);
  }

  void _missingOpposite(PendingRelationField field) {
    final self = field.owner.name == field.target;
    _diagnostics.error(
      DiagnosticCode.missingOppositeRelationField,
      'Relation field "${field.fieldName}" on "${field.owner.name}" has no '
      'opposite relation field on "${field.target}". Every relation needs a '
      'field on both sides${self ? ' (two fields for a self-relation)' : ''}'
      '${field.name == null ? '' : ' carrying the same @relation("${field.name}")'}.',
      field.declaration.name.span,
    );
  }

  void _ambiguous(List<PendingRelationField> fields) {
    final owner = fields.first.owner.name;
    final target = fields.first.target;
    final names = fields.map((f) => '"${f.fieldName}"').join(', ');
    for (final field in fields) {
      _diagnostics.error(
        DiagnosticCode.ambiguousRelation,
        'Ambiguous relation: the fields $names on "$owner" all refer to '
        '"$target"${field.name == null ? '' : ' with the name "${field.name}"'}. '
        'Give each relation its own name with @relation("<name>") on both of '
        'its sides.',
        field.declaration.name.span,
      );
    }
  }

  void _pair(PendingRelationField left, PendingRelationField right) {
    if (left.isList && right.isList) {
      _manyToMany(left, right);
    } else if (left.isList != right.isList) {
      final many = left.isList ? left : right;
      final one = left.isList ? right : left;
      _oneToMany(owning: one, list: many);
    } else {
      _oneToOne(left, right);
    }
  }

  // ---------------------------------------------------------------------
  // Many-to-many
  // ---------------------------------------------------------------------

  void _manyToMany(PendingRelationField left, PendingRelationField right) {
    for (final side in [left, right]) {
      if (side.fields != null || side.references != null) {
        _diagnostics.error(
          DiagnosticCode.invalidRelation,
          'Relation field "${side.fieldName}" on "${side.owner.name}" is one '
          'side of an implicit many-to-many relation (both sides are lists), '
          'so it cannot have "fields" or "references". For a join table '
          'with its own columns, model it explicitly as a third model.',
          (side.attribute ?? side.declaration).span,
        );
      }
      if (side.onDelete != null || side.onUpdate != null) {
        _diagnostics.error(
          DiagnosticCode.invalidRelation,
          'Referential actions cannot be set on implicit many-to-many '
          'relation field "${side.fieldName}" on "${side.owner.name}".',
          (side.attribute ?? side.declaration).span,
        );
      }
      // The join table references each model by a single-column primary key.
      final target = _modelsByName[side.target]!;
      if (target.singleIdField == null) {
        _diagnostics.error(
          DiagnosticCode.invalidRelation,
          'Relation field "${side.fieldName}" on "${side.owner.name}" refers '
          'to "${side.target}", which has no single-field @id. Models '
          'without one cannot take part in an implicit many-to-many '
          'relation; use an explicit join model instead.',
          side.declaration.name.span,
        );
      }
    }

    // Side A: lexicographically smaller model name; for a self-relation,
    // smaller field name.
    final byModel = left.owner.name.compareTo(right.owner.name);
    final leftIsA = byModel != 0
        ? byModel < 0
        : left.fieldName.compareTo(right.fieldName) < 0;
    final a = leftIsA ? left : right;
    final b = leftIsA ? right : left;

    final name = _relationName(a);
    _relations.add(Relation(
      name: name,
      isNameExplicit: a.name != null,
      kind: RelationKind.manyToMany,
      a: RelationSide(model: a.owner.name, field: a.fieldName),
      b: RelationSide(model: b.owner.name, field: b.fieldName),
      foreignKeyFields: const [],
      references: const [],
      onDelete: null,
      onUpdate: null,
      constraintName: null,
      joinTable: ImplicitJoinTable(name: '_$name'),
      span: a.span,
    ));
    _emitField(a, opposite: b, ownsKey: false);
    _emitField(b, opposite: a, ownsKey: false);
  }

  // ---------------------------------------------------------------------
  // One-to-many
  // ---------------------------------------------------------------------

  void _oneToMany({
    required PendingRelationField owning,
    required PendingRelationField list,
  }) {
    if (list.fields != null || list.references != null) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Relation field "${list.fieldName}" on "${list.owner.name}" is the '
        'list side of a one-to-many relation, so it cannot have "fields" or '
        '"references". They belong on "${owning.fieldName}" of '
        '"${owning.owner.name}".',
        (list.attribute ?? list.declaration).span,
      );
    }
    if (list.onDelete != null || list.onUpdate != null) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Referential actions belong on the side that holds the foreign key '
        '("${owning.fieldName}" on "${owning.owner.name}"), not on list '
        'field "${list.fieldName}".',
        (list.attribute ?? list.declaration).span,
      );
    }
    if (!owning.hasFields || !owning.hasReferences) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Relation field "${owning.fieldName}" on "${owning.owner.name}" must '
        'say which fields hold the foreign key: '
        '@relation(fields: [...], references: [...]).',
        owning.declaration.name.span,
      );
    }

    final key = _checkKey(owning);
    _addInlineRelation(RelationKind.oneToMany, owning, list, key);
  }

  // ---------------------------------------------------------------------
  // One-to-one
  // ---------------------------------------------------------------------

  void _oneToOne(PendingRelationField left, PendingRelationField right) {
    final leftOwns = left.hasFields || left.hasReferences;
    final rightOwns = right.hasFields || right.hasReferences;

    if (leftOwns && rightOwns) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Both "${left.fieldName}" on "${left.owner.name}" and '
        '"${right.fieldName}" on "${right.owner.name}" declare "fields" / '
        '"references". In a one-to-one relation only one side holds the '
        'foreign key.',
        (right.attribute ?? right.declaration).span,
      );
    }
    if (!leftOwns && !rightOwns) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Neither "${left.fieldName}" on "${left.owner.name}" nor '
        '"${right.fieldName}" on "${right.owner.name}" declares the foreign '
        'key. Add @relation(fields: [...], references: [...]) to one of '
        'them.',
        left.declaration.name.span,
      );
      _emitField(left, opposite: right, ownsKey: false);
      _emitField(right, opposite: left, ownsKey: false);
      return;
    }

    final owning = leftOwns ? left : right;
    final other = leftOwns ? right : left;

    if (!owning.hasFields || !owning.hasReferences) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Relation field "${owning.fieldName}" on "${owning.owner.name}" '
        'needs both "fields" and "references".',
        (owning.attribute ?? owning.declaration).span,
      );
    }
    if (!other.isOptional) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Relation field "${other.fieldName}" on "${other.owner.name}" is '
        'required, but the foreign key of this one-to-one relation is on '
        '"${owning.owner.name}", so the database cannot guarantee a row '
        'exists. Make it optional: "${other.declaration.type.name.name}?".',
        other.declaration.type.span,
      );
    }
    if (other.onDelete != null || other.onUpdate != null) {
      _diagnostics.error(
        DiagnosticCode.invalidRelation,
        'Referential actions belong on the side that holds the foreign key '
        '("${owning.fieldName}" on "${owning.owner.name}").',
        (other.attribute ?? other.declaration).span,
      );
    }

    final key = _checkKey(owning);
    _addInlineRelation(RelationKind.oneToOne, owning, other, key);
  }

  // ---------------------------------------------------------------------
  // Shared
  // ---------------------------------------------------------------------

  /// Validate `fields` / `references` of the side that holds the key and
  /// return the two name lists (empty when they could not be validated).
  ({List<String> fields, List<String> references}) _checkKey(
    PendingRelationField owning,
  ) {
    final fields = owning.fields ?? const <FieldReference>[];
    final references = owning.references ?? const <FieldReference>[];
    final target = _modelsByName[owning.target]!;
    var valid = fields.isNotEmpty && references.isNotEmpty;

    for (final field in fields) {
      if (owning.owner.stored.containsKey(field.name)) continue;
      valid = false;
      final isRelation = owning.owner.relationNamed(field.name) != null;
      _diagnostics.error(
        isRelation
            ? DiagnosticCode.invalidRelation
            : DiagnosticCode.unknownField,
        isRelation
            ? '"fields" of @relation on "${owning.fieldName}" lists relation '
                'field "${field.name}". It must list the scalar fields that '
                'hold the foreign key.'
            : '"fields" of @relation on "${owning.fieldName}" lists '
                '"${field.name}", which is not a field of '
                '"${owning.owner.name}".',
        field.span,
      );
    }
    for (final reference in references) {
      if (target.stored.containsKey(reference.name)) continue;
      valid = false;
      final isRelation = target.relationNamed(reference.name) != null;
      _diagnostics.error(
        isRelation
            ? DiagnosticCode.invalidRelation
            : DiagnosticCode.unknownField,
        isRelation
            ? '"references" of @relation on "${owning.fieldName}" lists '
                'relation field "${reference.name}" of "${target.name}". It '
                'must list scalar fields.'
            : '"references" of @relation on "${owning.fieldName}" lists '
                '"${reference.name}", which is not a field of '
                '"${target.name}".',
        reference.span,
      );
    }
    if (fields.isNotEmpty &&
        references.isNotEmpty &&
        fields.length != references.length) {
      valid = false;
      _diagnostics.error(
        DiagnosticCode.relationFieldCountMismatch,
        '@relation on "${owning.fieldName}" lists ${fields.length} field'
        '${fields.length == 1 ? '' : 's'} but ${references.length} '
        'reference${references.length == 1 ? '' : 's'}. Each foreign-key '
        'field needs exactly one referenced field.',
        (owning.attribute ?? owning.declaration).span,
      );
    }

    if (!valid) return (fields: const [], references: const []);
    return (
      fields: [for (final field in fields) field.name],
      references: [for (final reference in references) reference.name],
    );
  }

  void _addInlineRelation(
    RelationKind kind,
    PendingRelationField owning,
    PendingRelationField other,
    ({List<String> fields, List<String> references}) key,
  ) {
    _relations.add(Relation(
      name: _relationName(owning),
      isNameExplicit: owning.name != null,
      kind: kind,
      a: RelationSide(model: owning.owner.name, field: owning.fieldName),
      b: RelationSide(model: other.owner.name, field: other.fieldName),
      foreignKeyFields: key.fields,
      references: key.references,
      onDelete: owning.onDelete,
      onUpdate: owning.onUpdate,
      constraintName: owning.constraintName,
      joinTable: null,
      span: owning.span,
    ));
    _emitField(owning, opposite: other, ownsKey: true, key: key);
    _emitField(other, opposite: owning, ownsKey: false);
  }

  void _emitField(
    PendingRelationField field, {
    required PendingRelationField? opposite,
    required bool ownsKey,
    ({List<String> fields, List<String> references})? key,
  }) {
    final declaration = field.declaration;
    field.owner.resolvedRelations[field.fieldName] = RelationField(
      name: field.fieldName,
      arity: declaration.type.arity,
      isIgnored: field.isIgnored,
      documentation: declaration.documentation,
      span: declaration.span,
      relatedModel: field.target,
      relationName: _relationName(field),
      oppositeField: opposite?.fieldName,
      foreignKeyFields: ownsKey ? (key?.fields ?? const []) : const [],
      references: ownsKey ? (key?.references ?? const []) : const [],
      onDelete: field.onDelete,
      onUpdate: field.onUpdate,
      constraintName: field.constraintName,
    );
  }
}
