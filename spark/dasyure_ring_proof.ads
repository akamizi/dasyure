--  The instance gnatprove proves Dasyure_Ring through: a small
--  capacity, so the wrap-around is reached, on Integer.
pragma SPARK_Mode;
with Dasyure_Ring;

package Dasyure_Ring_Proof is new Dasyure_Ring
  (Element => Integer, Default => 0, Capacity => 7);
