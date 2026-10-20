package Stabbypossum_Visibility_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Mastodon_Visibility
     (Public_In_To   : Boolean;
      Public_In_CC   : Boolean;
      Followers_In_To : Boolean) return String
     with
       Global => null,
       Post =>
         (if Public_In_To then
            Mastodon_Visibility'Result = "public"
          elsif Public_In_CC then
            Mastodon_Visibility'Result = "unlisted"
          elsif Followers_In_To then
            Mastodon_Visibility'Result = "private"
          else
            Mastodon_Visibility'Result = "direct");
end Stabbypossum_Visibility_Helpers;
