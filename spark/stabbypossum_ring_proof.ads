--  The instance gnatprove proves Stabbypossum_Ring through: a small
--  capacity, so the wrap-around is reached, on Integer.
pragma SPARK_Mode;
with Stabbypossum_Ring;

package Stabbypossum_Ring_Proof is new Stabbypossum_Ring
  (Element => Integer, Default => 0, Capacity => 7);
