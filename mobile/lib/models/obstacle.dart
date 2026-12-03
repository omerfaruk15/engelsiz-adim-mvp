class Obstacle {
  final int id;
  final String obstacleType;
  final bool isTemporary;
  final String? description;
  final double latitude;
  final double longitude;
  final double trustScore;
  final String status;
  final double? distanceM;

  Obstacle({
    required this.id,
    required this.obstacleType,
    required this.isTemporary,
    this.description,
    required this.latitude,
    required this.longitude,
    required this.trustScore,
    required this.status,
    this.distanceM,
  });

  factory Obstacle.fromJson(Map<String, dynamic> json) {
    return Obstacle(
      id: (json['id'] as num).toInt(),
      obstacleType: json['obstacle_type'] as String,
      isTemporary: (json['is_temporary'] as bool?) ?? false,
      description: json['description'] as String?,
      latitude: (json['latitude'] as num).toDouble(),
      longitude: (json['longitude'] as num).toDouble(),
      trustScore: (json['trust_score'] as num).toDouble(),
      status: json['status'] as String,
      distanceM: json['distance_m'] != null
          ? (json['distance_m'] as num).toDouble()
          : null,
    );
  }
}