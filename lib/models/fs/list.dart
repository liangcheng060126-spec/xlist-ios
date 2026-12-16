import 'package:json_annotation/json_annotation.dart';
import '../object.dart';
part 'list.g.dart';

@JsonSerializable()
class FsListModel {
  FsListModel();

  @JsonKey(name: 'content')
  List<ObjectModel>? content;
  @JsonKey(name: 'total')
  int? total;
  @JsonKey(name: 'readme')
  String? readme;
  @JsonKey(name: 'write')
  bool? write;
  @JsonKey(name: 'provider')
  String? provider;

  factory FsListModel.fromJson(Map<String, dynamic> json) {
    final result = _$FsListModelFromJson(json);
    result.content?.removeWhere((o) => o.isDir == true && o.name == '.xlist-thumbnails');
    for (final object in result.content ?? <ObjectModel>[]) {
      object.provider ??= result.provider;
    }
    return result;
  }
  Map<String, dynamic> toJson() => _$FsListModelToJson(this);
}
