/* SUMATIVA SEMANA 5.- */

SET SERVEROUTPUT ON;

/* Variable BIND: Período a procesar (año) */
VAR b_periodo NUMBER;
EXEC :b_periodo := EXTRACT(YEAR FROM SYSDATE);

DECLARE
  /* VARRAY: Tipos de transacción a considerar */
  TYPE t_varray_tipo IS VARRAY(2) OF VARCHAR2(40);
  v_tipos t_varray_tipo := t_varray_tipo('Avance en Efectivo', 'Súper Avance en Efectivo');

  
  /* RECORD: Para trabajar con un registro PL/SQL */
  TYPE r_detalle IS RECORD (
    numrun              cliente.numrun%TYPE,
    dvrun               cliente.dvrun%TYPE,
    nro_tarjeta         tarjeta_cliente.nro_tarjeta%TYPE,
    nro_transaccion     transaccion_tarjeta_cliente.nro_transaccion%TYPE,
    fecha_transaccion   transaccion_tarjeta_cliente.fecha_transaccion%TYPE,
    tipo_transaccion    tipo_transaccion_tarjeta.nombre_tptran_tarjeta%TYPE,
    monto_base          transaccion_tarjeta_cliente.monto_transaccion%TYPE,
    tasa_interes        tipo_transaccion_tarjeta.tasaint_tptran_tarjeta%TYPE
  );
  

  /* Cursor explícito SIN PARÁMETRO: Trae el detalle de transacciones sin procesar */
  CURSOR c_detalle IS
    SELECT
      c.numrun,
      c.dvrun,
      tc.nro_tarjeta,
      ttc.nro_transaccion,
      ttc.fecha_transaccion,
      ttt.nombre_tptran_tarjeta                                                 AS TIPO_TRANSACCION,
      ttc.monto_transaccion                                                     AS MONTO_BASE,
      ttt.tasaint_tptran_tarjeta                                                AS TASA_INTERES
    FROM transaccion_tarjeta_cliente ttc
    INNER JOIN tarjeta_cliente tc
       ON tc.nro_tarjeta = ttc.nro_tarjeta
    INNER JOIN cliente c
       ON c.numrun = tc.numrun
    INNER JOIN tipo_transaccion_tarjeta ttt
       ON ttt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
    WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = :b_periodo
      AND ttt.nombre_tptran_tarjeta IN (v_tipos(1), v_tipos(2))
    ORDER BY ttc.fecha_transaccion ASC, c.numrun ASC;
      
  /* Cursor explícito CON PARÁMETRO: Totaliza por mes_año + tipo, 
     desde la tabla detalle ya cargada */
  CURSOR c_resumen (p_mes_anno VARCHAR2, p_tipo VARCHAR2) IS
    SELECT
      SUM(monto_transaccion)                                                    AS MONTO_TOTAL_TRANSACCIONES,
      SUM(aporte_sbif)                                                          AS APORTE_TOTAL_ABIF
        FROM detalle_aporte_sbif
       WHERE TO_CHAR(fecha_transaccion, 'MMYYYY') = p_mes_anno
         AND tipo_transaccion = p_tipo;
       
        
  /* Variables de proceso/control */
  v_reg r_detalle;
    
  v_total_registros       NUMBER := 0;
  v_iter_ok               NUMBER := 0;
    
  v_monto_total           NUMBER := 0;    -- monto con interés aplicado
  v_porc_aporte           NUMBER := 0;    -- % según TRAMO_APORTE_SBIF
  v_aporte_sbif           NUMBER := 0;    -- aporte calculado
    
  v_total_grupos          NUMBER := 0;
  v_grupos_ok             NUMBER := 0;
    
    
  /* EXCEPCIONES REQUERIDAS, al menos 3 tipos */
  /* 1. Predefinida: NO_DATA_FOUND, en caso de que no se encuentre un tramo
     2. No predefinida: Se manejará mediante WHEN OTHERS + SQLCODE/SQLERRM 
        Por ejemplo: ORA-06502 
     3. Definida por mi: Iteraciones incompletas */
  e_iteraciones_incompletas EXCEPTION;
    
  BEGIN
    /* TRUNCATE en tiempo de ejecucion (proceso repetible) */
    EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';
    
    /* Total de registros a procesar, para COMMIT condicionado */
    SELECT COUNT(*)
      INTO v_total_registros
      FROM transaccion_tarjeta_cliente ttc
     INNER JOIN tipo_transaccion_tarjeta ttt
        ON ttt.cod_tptran_tarjeta = ttc.cod_tptran_tarjeta
     WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = :b_periodo
       AND ttt.nombre_tptran_tarjeta IN (v_tipos(1), v_tipos(2));
       
    /* Carga DETALLE_APORTE_SBIF. Cálculos en PL/SQL, no en SELECT */
    OPEN c_detalle;
    LOOP
      FETCH c_detalle INTO v_reg;
      EXIT WHEN c_detalle%NOTFOUND;
      
      /* Validación simple */
      IF v_reg.monto_base <= 0 THEN
        RAISE_APPLICATION_ERROR(-20001,
          'Monto de transacción inválido (<=0). Nro_transaccion=' || v_reg.nro_transaccion ||
          ', Tarjeta=' || v_reg.nro_tarjeta || ', RUN=' || v_reg.numrun || '-' || v_reg.dvrun
        );
      END IF;
      
      /* Calcular monto total con interés */
      v_monto_total := ROUND(v_reg.monto_base + (v_reg.monto_base * v_reg.tasa_interes));
      
      /* Buscar porcentaje aporte según tramo TRAMO_APORTE_SBIF */
      BEGIN
        SELECT porc_aporte_sbif
          INTO v_porc_aporte
          FROM tramo_aporte_sbif
         WHERE v_monto_total BETWEEN tramo_inf_av_sav and tramo_sup_av_sav;
      EXCEPTION
        WHEN NO_DATA_FOUND THEN
          v_porc_aporte := 0;
      END;
      
      /* Calcular aporte SBIF completo */
      v_aporte_sbif := ROUND(v_monto_total * (v_porc_aporte / 100));
      
      /* Insertar detalle: monto_transaccion guardará el monto TOTAL con interés */
      INSERT INTO detalle_aporte_sbif
        (numrun, dvrun, nro_tarjeta, nro_transaccion, fecha_transaccion, tipo_transaccion, monto_transaccion, aporte_sbif)
      VALUES
        (v_reg.numrun, v_reg.dvrun, v_reg.nro_tarjeta, v_reg.nro_transaccion, v_reg.fecha_transaccion,
         v_reg.tipo_transaccion, v_monto_total, v_aporte_sbif);
         
      v_iter_ok := v_iter_ok + 1;
    END LOOP;
    CLOSE c_detalle;
    
    /* Carga RESUMEN_APORTE_SBIF (mes/año y tipo) */
    /* Total de grupos a generar (para control de iteraciones del resumen) */
    SELECT COUNT(*)
      INTO v_total_grupos
      FROM (
        SELECT TO_CHAR(fecha_transaccion, 'MMYYYY') mes_anno, tipo_transaccion
          FROM detalle_aporte_sbif
         GROUP BY TO_CHAR(fecha_transaccion, 'MMYYYY'), tipo_transaccion
      );
      
    FOR g IN (
      SELECT TO_CHAR(fecha_transaccion, 'MMYYYY')                               AS MES_ANNO, 
             tipo_transaccion                                                   AS TIPO_TRANSACCION
        FROM detalle_aporte_sbif
       GROUP BY TO_CHAR(fecha_transaccion, 'MMYYYY'), tipo_transaccion
       ORDER BY TO_DATE('01' || TO_CHAR(fecha_transaccion, 'MMYYYY'), 'DDMMYYYY') ASC,
                tipo_transaccion ASC
    ) LOOP
      DECLARE
        v_sum_monto  NUMBER := 0;
        v_sum_aporte NUMBER := 0;
      BEGIN
         OPEN c_resumen(g.MES_ANNO, g.TIPO_TRANSACCION);
        FETCH c_resumen INTO v_sum_monto, v_sum_aporte;
        CLOSE c_resumen;
       

        INSERT INTO resumen_aporte_sbif (mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif)
        VALUES (g.MES_ANNO, g.TIPO_TRANSACCION, NVL(v_sum_monto,0), NVL(v_sum_aporte,0));
       
        v_grupos_ok := v_grupos_ok + 1;
      END;
    END LOOP;
    
    /* COMMIT condicionado: Sólo si terminó OK y procesó TODO */
    IF v_iter_ok = v_total_registros AND v_grupos_ok = v_total_grupos THEN
      COMMIT;
      DBMS_OUTPUT.PUT_LINE('OK: Periodo ' || :b_periodo ||
                           ' | Detalle: ' || v_iter_ok || '/' || v_total_registros ||
                           ' | Resumen: ' || v_grupos_ok || '/' || v_total_grupos);
                           
    ELSE
      RAISE e_iteraciones_incompletas;
    END IF;
    
  EXCEPTION
    WHEN e_iteraciones_incompletas THEN
      ROLLBACK;
      DBMS_OUTPUT.PUT_LINE('ERROR: Iteraciones incompletas. Detalle ' ||
                           v_iter_ok || '/' || v_total_registros ||
                           ' | Resumen ' || v_grupos_ok || '/' || v_total_grupos);
                           
    WHEN OTHERS THEN
      ROLLBACK;
      
      /* Manejo de "no predefinida" */
      IF SQLCODE = -20001 THEN
        DBMS_OUTPUT.PUT_LINE('ERROR de validación (RAISE_APPLICATION_ERROR): ' || SQLERRM);
      ELSIF SQLCODE = -6502 THEN
        DBMS_OUTPUT.PUT_LINE('ERROR ORA-06502 (SQLCODE -6502): Numeric/Value Error. Detalle: ' || SQLERRM);
      ELSE
        DBMS_OUTPUT.PUT_LINE('ERROR inesperado: ' || SQLCODE || ' - ' || SQLERRM);
      END IF;
  END;
/


SELECT * 
FROM detalle_aporte_sbif;

/* Figura 2 */
SELECT * 
FROM resumen_aporte_sbif
ORDER BY TO_DATE('01' || mes_anno, 'DDMMYYYY'), tipo_transaccion;