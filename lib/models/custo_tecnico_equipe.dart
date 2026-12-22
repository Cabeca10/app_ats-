/// Registro individual de gastos de um técnico alocado no atendimento (ats_custos_equipe).
class CustoTecnicoEquipe {
  final String? id;
  final String chamadoId;
  final String tecnicoId;
  final String tecnicoNome;
  final double kmRodado;
  final double pedagio;
  final double refeicao;
  final double hospedagem;
  final double outrosCustos;
  final bool semGastos;
  final bool confirmado;
  final String? observacoes;

  const CustoTecnicoEquipe({
    this.id,
    required this.chamadoId,
    required this.tecnicoId,
    required this.tecnicoNome,
    this.kmRodado = 0.0,
    this.pedagio = 0.0,
    this.refeicao = 0.0,
    this.hospedagem = 0.0,
    this.outrosCustos = 0.0,
    this.semGastos = false,
    this.confirmado = true,
    this.observacoes,
  });

  double get totalDespesasExtras => pedagio + refeicao + hospedagem + outrosCustos;

  double calcularSubtotal({required double taxaKm}) {
    if (semGastos) return 0.0;
    return (kmRodado * taxaKm) + totalDespesasExtras;
  }

  static double _parseDouble(dynamic val) {
    if (val is num) return val.toDouble();
    if (val == null) return 0.0;
    return double.tryParse(val.toString().replaceAll(',', '.').trim()) ?? 0.0;
  }

  factory CustoTecnicoEquipe.fromMap(Map<String, dynamic> map) {
    return CustoTecnicoEquipe(
      id: map['id']?.toString(),
      chamadoId: map['chamado_id']?.toString() ?? '',
      tecnicoId: map['tecnico_id']?.toString() ?? '',
      tecnicoNome: map['tecnico_nome']?.toString() ?? '',
      kmRodado: _parseDouble(map['km_rodado']),
      pedagio: _parseDouble(map['pedagio']),
      refeicao: _parseDouble(map['refeicao']),
      hospedagem: _parseDouble(map['hospedagem']),
      outrosCustos: _parseDouble(map['outros_custos']),
      semGastos: map['sem_gastos'] == true,
      confirmado: map['confirmado'] != false,
      observacoes: map['observacoes']?.toString(),
    );
  }

  Map<String, dynamic> toUpsertMap() {
    return {
      'chamado_id': chamadoId,
      'tecnico_id': tecnicoId,
      'tecnico_nome': tecnicoNome,
      'km_rodado': semGastos ? 0.0 : kmRodado,
      'pedagio': semGastos ? 0.0 : pedagio,
      'refeicao': semGastos ? 0.0 : refeicao,
      'hospedagem': semGastos ? 0.0 : hospedagem,
      'outros_custos': semGastos ? 0.0 : outrosCustos,
      'sem_gastos': semGastos,
      'confirmado': confirmado,
      'observacoes': observacoes,
      'updated_at': DateTime.now().toIso8601String(),
    };
  }
}

/// Resumo do status de preenchimento de custos por toda a equipe alocada em um chamado.
class StatusCustosEquipeChamado {
  final String chamadoId;
  final bool principalConfirmado;
  final int totalAlocados;
  final int totalConfirmados;
  final List<String> pendentesNomes;

  const StatusCustosEquipeChamado({
    required this.chamadoId,
    required this.principalConfirmado,
    required this.totalAlocados,
    required this.totalConfirmados,
    required this.pendentesNomes,
  });

  bool get todosConfirmados => principalConfirmado && pendentesNomes.isEmpty;
}
